(ns kadi.client.app
  "Kadi browser client: magic-link auth, lobby, live game view.
   The SQL referee (cards-qxk.1) is the authority; this UI renders the
   subscribed state and forwards moves. Styling reuses the server app's
   game.css verbatim (public/css symlinks resources/public/css) so both
   clients look identical. Shared rules live in kadi.game (cards-qxk.2)."
  (:require [clojure.string :as str]
            [cljs.pprint :as pprint]
            [reagent.core :as r]
            [reagent.dom.client :as rdom]
            [reitit.core :as rfc]
            [reitit.frontend :as rf]
            [reitit.frontend.easy :as rfe]
            [kadi.client.config :as config]
            [kadi.client.db :as db]
            [kadi.game :as game]))

(defonce app-state
  (r/atom {:view :loading :auth-pending? true :user-id nil :email nil :username nil :email-input "" :username-input ""
           :notice nil :game nil :hand [] :my-status "normal" :my-seat 0
           :player-count 1 :selected [] :code "" :declare? false :maintain? false}))

(defonce channel (atom nil))

;; -- card presentation (mirrors views.clj) ------------------------------------

(def suits {"S" {:class "spades" :glyph "♠"}
            "H" {:class "hearts" :glyph "♥"}
            "D" {:class "diamonds" :glyph "♦"}
            "C" {:class "clubs" :glyph "♣"}})

(defn card-suit [card] (when (and card (pos? (count card))) (subs card (dec (count card)))))
(defn card-rank [card] (when (and card (pos? (count card))) (subs card 0 (dec (count card)))))

(defn card-label [card]
  (when card
    (str (card-rank card) (get-in suits [(card-suit card) :glyph] ""))))

(defn suit-class [card]
  (get-in suits [(card-suit card) :class] ""))

;; -- supabase helpers ---------------------------------------------------------

(defn- unwrap
  "Run promise p; on error show notice, on ok call (f data)."
  [p f]
  (-> p (.then (fn [res]
                 (let [{:keys [data error]} (js->clj res :keywordize-keys true)]
                   (if error
                     (swap! app-state assoc :notice (:message error))
                     (do (swap! app-state assoc :notice nil)
                         (f data))))))))

(defn refresh-game!
  "Refetch the game row, our hand, and our seat/status (RLS-filtered)."
  [game-id]
  (unwrap (-> db/client (.from "games") (.select "*") (.eq "id" game-id) (.single))
          (fn [game]
            (swap! app-state assoc :game game)
            ;; hands may return array or single object depending on RLS + supabase-js
            (unwrap (-> db/client (.from "hands") (.select "cards")
                        (.eq "game_id" game-id) (.maybeSingle))
                    (fn [row]
                      (let [cards (cond
                                    (vector? row) (:cards (first row))
                                    (map? row) (:cards row)
                                    :else [])]
                        (swap! app-state assoc :hand (or cards [])))))
            (unwrap (-> db/client (.from "game_players") (.select "status,seat")
                        (.eq "game_id" game-id)
                        (.eq "player_id" (:user-id @app-state))
                        (.maybeSingle))
                    (fn [row]
                      (let [data (if (vector? row) (first row) row)]
                        (swap! app-state assoc
                               :my-status (or (:status data) "normal")
                               :my-seat (or (:seat data) 0))))))))

(defn refresh-pile!
  "Fetch deck count from game_secrets via RPC (cards stay hidden)."
  [game-id]
  (unwrap (.rpc db/client "get_deck_count" (clj->js {:p_game_id game-id}))
          (fn [count] (swap! app-state assoc :deck-count (or count 0)))))

(defn refresh-hand-counts!
  "Fetch hand counts for all players via RPC (cards stay hidden)."
  [game-id]
  (unwrap (.rpc db/client "get_hand_counts" (clj->js {:p_game_id game-id}))
          (fn [rows]
            (let [arr (if (array? rows) rows (clj->js rows))
                  counts (into {} (map (fn [r] [(str (aget r "player_id"))
                                                (aget r "hand_count")])
                                       (array-seq arr)))]
              (swap! app-state assoc :hand-counts counts)))))

(defn refresh-count! [game-id]
  (unwrap (-> db/client (.from "game_players") (.select "player_id")
              (.eq "game_id" game-id))
          (fn [rows] (swap! app-state assoc :player-count (count rows)))))

;; These are referenced before their definitions below.
(declare fetch-player-names! fetch-games! navigate!)

(defn subscribe-game!
  "One channel per game: any new event refetches (RLS-filtered per subscriber)."
  [game-id]
  (when-let [ch @channel]
    (.removeChannel db/client ch))
  (let [ch (-> db/client
               (.channel (str "game-" game-id))
               (.on "postgres_changes"
                    (clj->js {:event "INSERT" :schema "public"
                              :table "game_events"
                              :filter (str "game_id=eq." game-id)})
                    (fn [_payload]
                      (refresh-game! game-id)
                      (refresh-pile! game-id)
                      (refresh-hand-counts! game-id)
                      (refresh-count! game-id)
                      (fetch-player-names! game-id)))
               (.subscribe))]
    (reset! channel ch)))

(defn load-game!
  "Load a game by short code. Looks up the game ID internally."
  [short-code]
  (unwrap (-> db/client (.from "games") (.select "*") (.eq "short_code" short-code) (.single))
          (fn [game]
            (let [game-id (:id game)]
              (swap! app-state assoc :game game :selected [] :declare? false)
              (refresh-game! game-id)
              (refresh-pile! game-id)
              (refresh-hand-counts! game-id)
              (refresh-count! game-id)
              (fetch-player-names! game-id)
              (subscribe-game! game-id)))))

(defn fetch-games! []
  "Load the user's games (active + finished) with player counts."
  (unwrap (-> db/client (.from "game_players")
              (.select "game_id, games(id, short_code, status, state, created_at)")
              (.eq "player_id" (:user-id @app-state))
              (.order "game_id" {:ascending false}))
          (fn [rows]
            (let [games (map :games rows)
                  game-ids (map :id games)]
              (if (seq game-ids)
                (unwrap (-> db/client (.from "game_players")
                            (.select "game_id")
                            (.in "game_id" (clj->js game-ids)))
                        (fn [all-players]
                          (let [counts (frequencies (map :game_id all-players))
                                games-with-count (map #(assoc % :player-count (get counts (:id %) 0)) games)]
                            (swap! app-state assoc
                                   :active-games (filter #(not= (:status %) "finished") games-with-count)
                                   :finished-games (filter #(= (:status %) "finished") games-with-count)))))
                (swap! app-state assoc :active-games [] :finished-games []))))))

(defn fetch-player-names! [game-id]
  "Load usernames for all players at a game.
   game_players has no FK to profiles, so we query both and merge client-side."
  (unwrap (-> db/client (.from "game_players")
              (.select "player_id, seat, status")
              (.eq "game_id" game-id)
              (.order "seat"))
          (fn [rows]
            (let [ids (map :player_id rows)]
              (if (seq ids)
                (unwrap (-> db/client (.from "profiles")
                            (.select "id, username")
                            (.in "id" (clj->js ids)))
                        (fn [profiles]
                          (let [by-id (into {} (map (juxt :id identity) profiles))]
                            (swap! app-state assoc :player-rows
                                   (mapv #(assoc % :profiles (get by-id (:player_id %))) rows)))))
                (swap! app-state assoc :player-rows []))))))

;; -- actions ------------------------------------------------------------------

(defn do-signin! [email]
  (unwrap (.signInWithOtp (.-auth db/client)
                          (clj->js {:email email
                                    :options {:emailRedirectTo
                                              (let [location (.-location js/window)
                                                    path (.-pathname location)]
                                                (str (.-origin location)
                                                     (when-not (= "/" path) path)))}}))
          (fn [_] (navigate! :check-email))))

(defn do-signout! []
  (unwrap (.signOut (.-auth db/client))
          (fn [_]
            (when-let [ch @channel]
              (.removeChannel db/client ch)
              (reset! channel nil))
            (reset! app-state {:view :signin :user-id nil :email nil :username nil :email-input "" :username-input ""
                               :notice nil :game nil :hand [] :my-status "normal"
                               :my-seat 0 :player-count 1
                               :selected [] :code "" :declare? false :maintain? false})
            (navigate! :signin))))

(defn db-card->game-card
  "Convert DB card string (\"8H\") to kadi.cards map ({:suit :hearts :rank \"8\"})."
  [s]
  (when (and s (pos? (count s)))
    (let [rank (subs s 0 (dec (count s)))
          suit-letter (subs s (dec (count s)))
          suit (case suit-letter
                 "H" :hearts "D" :diamonds "C" :clubs "S" :spades nil)]
      (when suit {:suit suit :rank rank}))))

(defn game-card->db
  "Inverse of db-card->game-card: {:suit :hearts :rank \"8\"} -> \"8H\"."
  [{:keys [suit rank]}]
  (when (and suit rank)
    (str rank (case suit :hearts "H" :diamonds "D" :clubs "C" :spades "S"))))

(defn game-card->display
  "Render a kadi.cards map as display text, e.g. {:suit :hearts :rank \"8\"} -> \"8♥\"."
  [card]
  (when card
    (let [glyph (case (:suit card)
                  :hearts "♥" :diamonds "♦" :clubs "♣" :spades "♠" "")]
      (str (:rank card) glyph))))

(defn game-card->suit-class
  "CSS class for a kadi.cards map, e.g. :hearts -> \"hearts\"."
  [card]
  (when card (name (:suit card))))

(defn do-create! []
  (let [code (let [c (:code @app-state)] (if (empty? c) (game/generate-short-code) c))]
    (unwrap (.rpc db/client "create_game" (clj->js {:p_short_code code}))
            (fn [_]
              (navigate! :game {:code code})))))

(defn do-join! []
  (unwrap (.rpc db/client "join_game" (clj->js {:p_short_code (:code @app-state)}))
          (fn [_]
            (navigate! :game {:code (:code @app-state)}))))

(defn do-start! []
  (unwrap (.rpc db/client "start_game" (clj->js {:p_game_id (:id (:game @app-state))}))
          (fn [_]
            (let [gid (:id (:game @app-state))]
              (refresh-game! gid)
              (fetch-player-names! gid)))))

(defn do-play! []
  (let [{:keys [game selected declare?]} @app-state]
    (unwrap (.rpc db/client "play_cards"
                  (clj->js {:p_game_id (:id game)
                            :p_cards (vec (keep game-card->db selected))
                            :p_declare_kadi (boolean declare?)}))
            (fn [_] (swap! app-state assoc :selected [] :declare? false)))))

(defn do-draw! []
  (let [{:keys [game maintain?]} @app-state]
    (unwrap (.rpc db/client "draw_card"
                  (clj->js {:p_game_id (:id game) :p_maintain_kadi (boolean maintain?)}))
            (fn [_] (swap! app-state assoc :maintain? false)))))

(defn do-accept! []
  (unwrap (.rpc db/client "accept_penalty" (clj->js {:p_game_id (:id (:game @app-state))}))
          (fn [_] nil)))

(defn do-answer! []
  (unwrap (.rpc db/client "answer_question" (clj->js {:p_game_id (:id (:game @app-state))}))
          (fn [_] nil)))

(defn do-suit! [suit]
  (unwrap (.rpc db/client "select_suit"
                (clj->js {:p_game_id (:id (:game @app-state)) :p_suit suit}))
          (fn [_] nil)))

;; -- auth state ---------------------------------------------------------------

(defn do-set-username! [username]
  (let [u (.trim (or username ""))]
    (if (< (count u) 3)
      (swap! app-state assoc :notice "Username must be at least 3 characters")
      (unwrap (-> db/client (.from "profiles")
                  (.upsert (clj->js {:id (:user-id @app-state) :username u})))
              (fn [_] (swap! app-state assoc :username u :username-input "") (navigate! :home))))))

(defn fetch-profile! [user-id]
  "Load the profile for a signed-in user. No row -> prompt for a username."
  (unwrap (-> db/client (.from "profiles") (.select "*") (.eq "id" user-id) (.maybeSingle))
          (fn [profile]
            (if profile
              (swap! app-state assoc :username (:username profile))
              (navigate! :choose-username)))))

(defn init-auth! []
  (-> (unwrap (.getSession (.-auth db/client))
              (fn [data]
                (when-let [{:keys [id email]} (get-in data [:session :user])]
                  (swap! app-state assoc :user-id id :email email)
                  (fetch-profile! id)
                  (let [{:keys [view game-code]} @app-state]
                    (case view
                      (:home :games) (fetch-games!)
                      :game (load-game! game-code)
                      nil)))))
      (.finally #(swap! app-state assoc :auth-pending? false)))
  (.onAuthStateChange
   (.-auth db/client)
   (fn [event session]
     (let [session (js->clj session :keywordize-keys true)
           user (:user session)]
       (case event
         "SIGNED_IN"
         (when (and user
                    (not (:auth-pending? @app-state))
                    (not= (:id user) (:user-id @app-state)))
           (swap! app-state assoc :user-id (:id user) :email (:email user))
           ;; Run Supabase queries after the auth callback releases its lock.
           (js/setTimeout
            (fn []
              (fetch-profile! (:id user))
              (let [{:keys [view game-code]} @app-state]
                (case view
                  (:home :games) (fetch-games!)
                  :game (load-game! game-code)
                  nil)))
            0))
         "SIGNED_OUT"
         (swap! app-state assoc :user-id nil :email nil :username nil)
         nil)))))

;; -- views (backend class names from game.css) -----------------------------------

(defn layout [title & body]
  (let [{:keys [email username]} @app-state]
    [:div
     [:nav
      [:div.flex-row
       [:a {:href "#" :on-click (fn [e] (.preventDefault e) (navigate! :home))} [:strong "Kadi"]]
       (when email
         (list
          ^{:key "nav-games"} [:a {:href "#" :on-click (fn [e] (.preventDefault e) (navigate! :games))} "My Games"]
          ^{:key "nav-join"} [:a {:href "#" :on-click (fn [e] (.preventDefault e) (navigate! :join))} "Join Game"]))]
      (if email
        [:div
         [:span (str "Hi, " (or username email) " ")]
         [:form {:class "inline"}
          [:button.btn.btn-secondary {:type "button" :on-click do-signout!} "Sign out"]]]
        [:a.btn.btn-primary {:href "#" :on-click (fn [e] (.preventDefault e) (navigate! :signin))} "Sign in"])]
     (when-let [n (:notice @app-state)]
       [:div.flash.flash-info n])
     (into [:div] body)]))

;; -- reitit router ---------------------------------------------------------------
;; Routes: #/ (home), #/join, #/games, #/games/:id, #/signin, #/check-email
;; Refresh-safe: the URL is the source of truth for which page to show.

(def routes
  [["/" {:name :home :view :home}]
   ["/join" {:name :join :view :join}]
   ["/games" {:name :games :view :games}]
   ["/games/:code" {:name :game :view :game}]
   ["/signin" {:name :signin :view :signin}]
   ["/check-email" {:name :check-email :view :check-email}]
   ["/choose-username" {:name :choose-username :view :choose-username}]])

(def router (rfc/router routes))

(defn navigate!
  "Navigate by route name. Sets the hash which triggers hashchange -> handle-route!."
  ([route]
   (let [match (rfc/match-by-name router route)]
     (set! (.. js/window -location -hash) (str "#" (:path match)))))
  ([route params]
   (let [match (rfc/match-by-name router route params)]
     (set! (.. js/window -location -hash) (str "#" (:path match))))))

(defn handle-route! []
  (let [hash (.. js/window -location -hash)
        path (if (and hash (seq hash)) (subs hash 1) "/")
        match (rfc/match-by-path router path)
        {:keys [path-params data]} match
        view (or (:view data) :home)
        code (:code path-params)
        prev-view (:view @app-state)
        prev-code (:game-code @app-state)]
    (when-not (and (= view prev-view) (= code prev-code))
      (js/setTimeout
       (fn []
         (swap! app-state assoc :view view :game-code code)
         (case view
           :games (when (:user-id @app-state) (fetch-games!))
           :home (when (:user-id @app-state) (fetch-games!))
           :game (when (:user-id @app-state) (load-game! code))
           nil))
       0))))

(defn init-router! []
  (.addEventListener js/window "hashchange" handle-route!)
  (handle-route!))

(defn signin-view []
  (let [email (:email-input @app-state)]
    [layout "Sign In"
     [:div.card
      [:h2 "Sign in to Kadi"]
      [:p "Enter your email and we'll send you a sign-in link."]
      [:div.form-group
       [:label {:for "email"} "Email"]
       [:input {:type "email" :id "email" :name "email"
                :placeholder "you@example.com" :value email
                :autoFocus true
                :on-change #(swap! app-state assoc :email-input (-> % .-target .-value))}]]
      [:button.btn.btn-primary {:on-click #(do-signin! (:email-input @app-state))}
       "Send sign-in link"]]]))

(defn choose-username-view []
  (let [username-input (:username-input @app-state)]
    [layout "Choose a username"
     [:div.card
      [:h2 "Choose a username"]
      [:p "Pick a name other players will see. 3+ characters, unique."]
      [:div.form-group
       [:label {:for "username"} "Username"]
       [:input {:type "text" :id "username" :name "username"
                :placeholder "alice" :value username-input
                :autoFocus true
                :on-change #(swap! app-state assoc :username-input (-> % .-target .-value))}]]
      [:button.btn.btn-primary {:on-click #(do-set-username! (:username-input @app-state))}
       "Save username"]]]))

(defn game-label
  "Format game for list display: Game JTALS3 (2 players) - live"
  [g]
  (let [status (:status g)
        player-count (:player-count g)]
    (str "Game " (:short_code g)
         (when (pos? (or player-count 0)) (str " (" player-count " players)"))
         (when status (str " - " (name (keyword status)))))))

(defn home-view []
  (let [{:keys [active-games]} @app-state]
    [layout "Kadi"
     [:div.card
      [:h2 "Welcome to Kadi!"]
      [:p "A multiplayer card game."]
      [:div.flex-row
       [:button.btn.btn-primary {:on-click do-create!} "Create Game"]
       [:button.btn.btn-secondary {:on-click #(navigate! :games)} "My Games"]]]
     (when (seq active-games)
       [:div.card
        [:h3 "Your Active Games"]
        [:ul.game-list
         (for [g active-games]
           ^{:key (:id g)}
           [:li
            [:a {:href "#" :on-click (fn [e] (.preventDefault e) (navigate! :game {:code (:short_code g)}))}
             (game-label g)]])]])]))

(defn join-view []
  (let [code (:code @app-state)]
    [layout "Join Game"
     [:div.card
      [:h2 "Join a Game"]
      [:p "Enter the 6-character game code to join."]
      [:div.form-group
       [:label {:for "code"} "Game Code"]
       [:input {:type "text" :id "code" :name "code"
                :placeholder "e.g., ABC123" :value code
                :autoFocus true :max-length 6
                :style {:text-transform "uppercase"}
                :on-change #(swap! app-state assoc :code (-> % .-target .-value))}]]
      [:button.btn.btn-primary {:on-click do-join!} "Join Game"]]]))

(defn games-list-view []
  (let [{:keys [active-games finished-games]} @app-state]
    [layout "Games"
     [:div.flex-between.mb-2
      [:h2 {:style {:margin 0}} "Active Games"]
      [:button.btn.btn-primary {:on-click #(navigate! :join)} "Join with Code"]]
     [:div.card
      [:button.btn.btn-primary.mb-2 {:on-click do-create!} "Create New Game"]
      (if (seq active-games)
        [:ul.game-list
         (for [g active-games]
           ^{:key (:id g)}
           [:li.flex-between
            [:span (game-label g)]
            [:a.btn.btn-primary {:href "#" :on-click (fn [e] (.preventDefault e) (navigate! :game {:code (:short_code g)}))} "Continue"]])]
        [:p "No active games. Create one!"])]
     (when (seq finished-games)
       [:div
        [:div.mt-4.mb-2
         [:h2 {:style {:margin 0}} "Past Games"]]
        [:div.card
         [:ul.game-list
          (for [g finished-games]
            ^{:key (:id g)}
            [:li.flex-between
             [:span (game-label g)]
             [:a.btn.btn-secondary {:href "#" :on-click (fn [e] (.preventDefault e) (navigate! :game {:code (:short_code g)}))} "View"]])]]])]))

(defn effect-class [t]
  (cond
    (= t "penalty") "penalty"
    (= t "select-suit") "select-suit"
    (= t "suit-selected") "suit-selected"
    (= t "awaiting-answer") "awaiting-answer"
    :else ""))

(defn effect-text [e]
  (let [{:keys [type penalty-type suit]} e]
    (cond
      (= type "penalty") (str "Penalty: draw " (if (= penalty-type "two") 2 3))
      (= type "awaiting-answer") "Question asked — answer by drawing"
      (= type "select-suit") "Ace played — choose a suit"
      (= type "suit-selected") (str "Active suit: " suit)
      :else type)))

(defn db-effect->game-effect
  "Convert an effect from DB JSON (string keys, letter suits) to the
   keyword form kadi.game/play-view expects: {\"type\":\"penalty\" → :penalty,
   \"penalty-type\":\"three\" → :three, \"suit\":\"H\" → :hearts."
  [e]
  (into {} (map (fn [[k v]]
                  (let [kw (keyword k)]
                    [kw (case kw
                          :type (keyword v)
                          :penalty-type (keyword v)
                          :suit (case v "H" :hearts "D" :diamonds "C" :clubs "S" :spades v)
                          v)]))
                e)))

(defn build-game-state
  "Construct a kadi.game/play-view-compatible state map from DB rows.
   Converts string cards (\"8H\") to kadi.cards maps ({:suit :hearts :rank \"8\").
   All player IDs are strings to match play-view's lookups.
   IMPORTANT: keys must be nested [:zones :hands] not :zones/hands —
   play-view uses (get-in state [:zones :hands ...])."
  [game player-rows hands deck-count hand-counts]
  (let [players (mapv (fn [p] {:id (str (:player_id p))
                               :name (or (get-in p [:profiles :username])
                                         (str "Seat " (inc (:seat p))))
                               :status (keyword (or (:status p) "normal"))})
                      player-rows)
        ;; Current user's hand: real cards. Other players: placeholder
        ;; vector of correct length (cards hidden by RLS; play-view uses
        ;; (count (get-hand ...)) for :hand-count).
        my-cards (into {} (map (fn [h] [(str (:player_id h))
                                        (vec (keep db-card->game-card (:cards h)))])
                               hands))
        hands-map (into {} (map (fn [p]
                                  (let [pid (str (:player_id p))]
                                    [pid (or (get my-cards pid)
                                             (vec (repeat (get hand-counts pid 0) nil)))]))
                                player-rows))
        state-json (:state game)
        current-id (str (:current_player_id game))
        current-idx (or (first (keep-indexed
                                (fn [i p] (when (= (str (:player_id p)) current-id) i))
                                player-rows)) 0)
        played (mapv db-card->game-card (:played_stack state-json))]
    {:players players
     :zones {:hands hands-map
             :played-stack played
             :deck (vec (repeat (or deck-count 0) nil))}
     :current-player-index current-idx
     :status (keyword (or (:status game) (:status state-json) "lobby"))
     :winner (:winner state-json)
     :direction (keyword (or (:direction state-json) "clockwise"))
     :effects (mapv db-effect->game-effect (or (:effects state-json) []))}))

(defn game-lobby-view []
  (let [{:keys [game player-rows player-count user-id]} @app-state
        short-code (:short_code game)
        can-start? (>= player-count 2)
        ;; Creator = seat 0 (first player), matching lobby-status-fragment.
        creator? (= 0 (:seat (first (filter #(= (str (:player_id %)) (str user-id)) player-rows))))
        seated? (some #(= (str (:player_id %)) (str user-id)) player-rows)]
    [:div
     [:div.card
      [:h2 "Game Lobby"]
      [:p "Share this code with friends to let them join:"]
      [:div.game-code
       [:code short-code]]]
     [:div.card
      [:div.flex-between
       [:h3 "Players in this game"]
       [:button.btn.btn-secondary
        {:on-click #(do (refresh-count! (:id game)) (fetch-player-names! (:id game)))} "Refresh"]]
      [:ul.game-list
       (if (seq player-rows)
         (for [p player-rows]
           ^{:key (:player_id p)}
           [:li (or (get-in p [:profiles :username]) (str "Seat " (inc (:seat p))))])
         (for [i (range player-count)]
           ^{:key i}
           [:li (str "Player " (inc i))]))]]
     [:div.card
      (cond
        (and seated? can-start? creator?)
        [:button.btn.btn-primary {:on-click do-start!} "Start Game"]

        (and seated? can-start? (not creator?))
        [:p "Waiting for the game creator to start..."]

        seated?
        [:p "Waiting for more players... (need at least 2)"]

        :else
        [:button.btn.btn-primary {:on-click do-join!} "Join Game"])]]))

(defn game-view []
  (let [{:keys [game player-rows hand user-id selected declare? maintain?]} @app-state
        state (build-game-state game player-rows [{:player_id user-id :cards hand}] (:deck-count @app-state) (:hand-counts @app-state))
        vm (game/play-view state (str user-id))
        {:keys [my-turn? finished? winner-name current-name top-card deck-count
                direction banner penalty? penalty-draw-count can-block? players my-hand
                my-status mode]} vm
        short-code (:short_code game)
        pending-select? (= mode :select-suit)
        pending-answer? (= mode :answer)
        pending-penalty? penalty?
        can-block? (boolean can-block?)
        debug-state {:game (select-keys game [:id :short_code :status :state_sequence :current_player_id :state])
                     :projection (select-keys state [:status :current-player-index :direction :effects :winner])
                     :played-stack (get-in state [:zones :played-stack])
                     :players players
                     :my-hand my-hand
                     :deck-count deck-count
                     :view {:mode mode :my-turn? my-turn? :current-player current-name :banner banner}}]
    (if (= mode :lobby)
      [game-lobby-view]
      [layout (str "Game " short-code)
       [:div.game-content {:class (str (when my-turn? " is-active-turn")
                                       (when (and (not my-turn?) (not finished?)) " is-waiting"))}
        (when finished?
          [:div.game-finished-banner
           [:h2 "🎉 Game Finished! 🎉"]
           [:p "Winner: " (or winner-name "—")]
           [:button.btn {:on-click #(navigate! :games)} "Back to Games"]])
        [:div.game-state-zone
         [:span.game-code-chip short-code]
         (when (and banner (not= :none (:kind banner)))
           (if (= :suit-selected (:kind banner))
             (let [suit (:suit banner)
                   glyph (case suit :hearts "♥" :diamonds "♦" :clubs "♣" :spades "♠" "")
                   glyph-class (if (#{:hearts :diamonds} suit) "suit-glyph-red" "suit-glyph-black")
                   suit-display (str glyph " " (str/capitalize (name suit)))]
               [:div.effect-banner.suit-selected
                "🎴 Required suit: "
                [:span {:class glyph-class} glyph]
                (str " " (str/capitalize (name suit)))])
             [:div {:class (str "effect-banner " (name (:kind banner)))}
              (:text banner)]))
         (when top-card
           [:div.hero-card-area
            [:div {:class (str "top-card " (game-card->suit-class top-card))}
             (game-card->display top-card)]])
         [:p.game-meta
          (str deck-count " cards in deck")
          (when direction (str " • " (str/capitalize (name direction))))
          (when (= my-status :kadi) " • Kadi declared")]]
        [:div.scoreboard
         (for [p players]
           ^{:key (:id p)}
           [:div {:class (str "scoreboard__row"
                              (when (:current? p) " scoreboard__row--active")
                              (when (:kadi? p) " scoreboard__row--kadi"))}
            [:span.scoreboard__name (:name p)]
            [:span.scoreboard__cards
             (for [i (range (:hand-count p))]
               ^{:key (str (:id p) "-" i)}
               [:span.scoreboard__mini-card])]
            [:span.scoreboard__status (:status-text p)]])]
        (when (some? my-status)
          [:div.card {:id "my-hand"}
           [:h3 "Your Hand"]
           (when (and (not my-turn?) (not finished?))
             [:p.waiting-label (str "Waiting for " current-name "...")])
           (cond
             (= mode :cardless)
             [:div.action-area
              [:div.effect-banner.cardless-warning
               [:p {:style {:margin 0 :font-weight "bold"}}
                "⚠️ You are CARDLESS — you must draw a card first!"]]
              [:div.action-buttons
               [:button.btn.btn-primary.btn-action {:style {:flex 1} :on-click do-draw!} "Draw Card"]]]

             (= mode :answer)
             (list
              [:div.hand
               (for [c my-hand]
                 ^{:key (game-card->display c)}
                 [:div {:class (str "playing-card " (game-card->suit-class c))}
                  (game-card->display c)])]
              [:div.action-area
               [:div.action-buttons
                [:button.btn.btn-primary.btn-action {:style {:flex 1} :on-click do-answer!} "Draw to Answer"]]])

             (= mode :select-suit)
             (list
              [:div.hand
               (for [c my-hand]
                 ^{:key (game-card->display c)}
                 [:div {:class (str "playing-card " (game-card->suit-class c))}
                  (game-card->display c)])]
              [:div.mt-2
               [:p {:style {:font-weight "500"}} "Select a suit:"]
               [:div.suit-picker
                (for [[id glyph label red?] [["H" "♥" "Hearts" true] ["D" "♦" "Diamonds" true] ["C" "♣" "Clubs" false] ["S" "♠" "Spades" false]]]
                  ^{:key id}
                  [:button {:class (str "btn btn-secondary " (if red? "suit-red-btn" "suit-black-btn"))
                            :on-click #(do-suit! id)}
                   (str glyph " " label)])]])

             :else
             [:div
              [:div.hand
               (for [c my-hand]
                 ^{:key (game-card->display c)}
                 [:div {:class (str "playing-card " (game-card->suit-class c)
                                    (when (some #{c} selected) " selected"))
                        :on-click #(swap! app-state update :selected
                                          (fn [s] (if (some #{c} s)
                                                    (vec (remove #{c} s))
                                                    (conj (vec s) c))))}
                  (game-card->display c)])]
              (when (and my-turn? (not finished?))
                [:div.action-area
                 [:div.action-buttons
                  (let [selected-labels (str/join ", " (map game-card->display selected))
                        block-btn-text (cond
                                         (not can-block?) "No card to block"
                                         (empty? selected) "Select a Card to Block"
                                         :else (str "Play " selected-labels " to Block"))
                        play-btn-text (if (empty? selected)
                                        "Play Selected"
                                        (str "Play " selected-labels))]
                    (if pending-penalty?
                      (list
                       [:button.btn.btn-primary.btn-action-block
                        {:key "block" :disabled (or (not can-block?) (empty? selected)) :on-click do-play!}
                        block-btn-text]
                       [:button.btn.btn-danger-outline.btn-action-accept
                        {:key "accept" :on-click do-accept!}
                        (str "Accept — Draw " penalty-draw-count)])
                      (list
                       [:button.btn.btn-primary.btn-action-block
                        {:key "play" :disabled (empty? selected) :on-click do-play!}
                        play-btn-text]
                       [:button.btn.btn-secondary.btn-action-accept
                        {:key "draw" :on-click do-draw!} "Draw Card"])))]
                 (when (and (not= my-status :kadi) (seq my-hand))
                   [:label.kadi-toggle-inline
                    [:input {:type "checkbox" :checked declare?
                             :on-change #(swap! app-state assoc :declare?
                                                (-> % .-target .-checked))}]
                    [:span.toggle-slider-sm]
                    [:span.kadi-toggle-text-sm "Declare Kadi"]])
                 (when (and (= my-status :kadi) (not pending-answer?) (not pending-penalty?))
                   [:div.maintain-kadi-section
                    [:label.kadi-toggle-inline
                     [:input {:type "checkbox" :checked maintain?
                              :on-change #(swap! app-state assoc :maintain?
                                                 (-> % .-target .-checked))}]
                     [:span.toggle-slider-sm]
                     [:span.kadi-toggle-text-sm "Keep Kadi when drawing"]]])])])])
        [:details [:summary "Debug state"]
         [:pre {:style {:whiteSpace "pre-wrap" :overflowWrap "anywhere"}}
          (with-out-str (pprint/pprint debug-state))]]]])))

(defn check-email-view []
  (let [email (:email-input @app-state)]
    [layout "Check Your Email"
     [:div.card
      [:h2 "Check your email"]
      [:p "We sent a sign-in link"
       (when (seq email) [:<> " to " [:strong email]])
       ". Click the link in the email to sign in. The link expires in 30 minutes."]
      [:p [:a {:href "#" :on-click (fn [e] (.preventDefault e) (navigate! :signin))} "Didn't receive it? Try again"]]]]))

;; Form-2 component: inner fn runs each render and dereferences @app-state,
;; so Reagent tracks it and re-renders on atom changes.
(defn landing-view []
  [:div.kadi-landing
   [:header.landing-header.landing-wrap
    [:a.landing-brand {:href "#/"} [:span {:aria-hidden true} "♠"] " Kadi"]
    [:a.landing-nav-link {:href "#/signin"} "Sign in"]]
   [:main
    [:section.landing-hero
     [:div.landing-wrap.landing-hero-grid
      [:div
       [:h1 "Play Kadi online"]
       [:p.landing-intro "Kadi is a Kenyan multiplayer card game. Match cards by suit or rank, declare Kadi, and be the first to empty your hand with a legal finish."]
       [:div.landing-actions
        [:a.landing-cta {:href "#/signin"} "Sign in to play"]
        [:a.landing-rules-link {:href "#how-to-play"} "How to play"]]
       [:p.landing-email "We’ll email you a sign-in link."]]
      [:figure.landing-example
       [:div.landing-cards {:aria-hidden true}
        [:div [:span.landing-card "7" [:span "♥"]] [:span "Top card"]]
        [:div [:span.landing-card "5" [:span "♥"]] [:span "Your play"]]]
       [:figcaption "A five of hearts can follow a seven of hearts because both are hearts."]]]]
    [:section.landing-wrap.landing-rules {:id "how-to-play" :aria-labelledby "rules-title"}
     [:h2 {:id "rules-title"} "How to play"]
     [:ol.landing-steps
      [:li
       [:h3 "Match or draw"]
       [:p "On a regular turn, match the top card’s suit or rank. If you can’t play, draw a card and pass the turn."]]
      [:li
       [:h3 "Watch the action cards"]
       [:p "An Ace can change the suit, a Jack skips, and a King reverses play. Twos and threes create draw penalties. Queens and eights are questions you need to answer."]]
      [:li
       [:h3 "Declare Kadi"]
       [:p "Declare Kadi when the cards you’ll have left can finish in one legal play. Use that play to empty your hand and win."]]]]
    [:section.landing-wrap.landing-join
     [:div
      [:h2 "Play with friends"]
      [:p "Sign in, create a game, and share its code. If a friend already has a code, sign in and choose Join Game."]]
     [:a.landing-cta {:href "#/signin"} "Sign in to play"]]]])

(defn root-view []
  (fn []
    (let [{:keys [view user-id auth-pending?]} @app-state]
      (case view
        :loading [:p.loading "Loading…"]
        :signin [signin-view]
        :check-email [check-email-view]
        (cond
          auth-pending? [:p.loading "Loading…"]
          (= view :home) (if user-id [home-view] [landing-view])
          (nil? user-id) [signin-view]
          :else (case view
                  :choose-username [choose-username-view]
                  :join [join-view]
                  :games [games-list-view]
                  :game [game-view]))))))

;; -- entry --------------------------------------------------------------------

(defonce react-root (atom nil))

(defn ^:dev/after-load start []
  (init-router!)
  (let [container (.getElementById js/document "app")
        root (or @react-root (reset! react-root (rdom/create-root container)))]
    (rdom/render root [root-view])))

(defn init []
  (set! (.-__kadi_booted js/window) true)
  (when (or (empty? config/supabase-url) (empty? config/supabase-anon-key))
    (swap! app-state assoc :notice "Missing SUPABASE_URL / SUPABASE_ANON_KEY at build time."))
  (init-auth!)
  (start))
