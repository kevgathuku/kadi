(ns kadi.client.app
  "Kadi browser client: magic-link auth, lobby, live game view.
   The SQL referee (cards-qxk.1) is the authority; this UI renders the
   subscribed state and forwards moves. Styling reuses the server app's
   game.css verbatim (public/css symlinks resources/public/css) so both
   clients look identical. Shared rules live in kadi.game (cards-qxk.2)."
  (:require [reagent.core :as r]
            [reagent.dom.client :as rdom]
            [kadi.client.config :as config]
            [kadi.client.db :as db]))

(defonce app-state
  (r/atom {:view :loading :user-id nil :email nil :email-input ""
           :notice nil :game nil :hand [] :my-status "normal" :my-seat 0
           :player-count 1 :selected #{} :code "" :declare? false :maintain? false}))

(defonce channel (atom nil))

;; -- card presentation (mirrors views.clj) ------------------------------------

(def suits {"S" {:class "spades" :glyph "♠"}
             "H" {:class "hearts" :glyph "♥"}
             "D" {:class "diamonds" :glyph "♦"}
             "C" {:class "clubs" :glyph "♣"}})

(defn card-suit [card] (subs card (dec (count card))))
(defn card-rank [card] (subs card 0 (dec (count card))))

(defn card-label [card]
  (str (card-rank card) (get-in suits [(card-suit card) :glyph])))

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
            (unwrap (-> db/client (.from "hands") (.select "cards")
                                  (.eq "game_id" game-id) (.single))
                    (fn [row] (swap! app-state assoc :hand (:cards row))))
            (unwrap (-> db/client (.from "game_players") (.select "status,seat")
                                  (.eq "game_id" game-id)
                                  (.eq "player_id" (:user-id @app-state))
                                  (.single))
                    (fn [row] (swap! app-state assoc
                                     :my-status (:status row)
                                     :my-seat (:seat row))))
            )))

(defn refresh-count! [game-id]
  (unwrap (-> db/client (.from "game_players") (.select "player_id")
                        (.eq "game_id" game-id))
          (fn [rows] (swap! app-state assoc :player-count (count rows)))))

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
                    (fn [_payload] (refresh-game! game-id) (refresh-count! game-id)))
               (.subscribe))]
    (reset! ch channel)))

(defn load-game! [game-id]
  (refresh-game! game-id)
  (refresh-count! game-id)
  (subscribe-game! game-id)
  (swap! app-state assoc :view :game :selected #{} :declare? false))

;; -- actions ------------------------------------------------------------------

(defn do-signin! [email]
  (unwrap (.signInWithOtp (.-auth db/client)
                          (clj->js {:email email
                                    :options {:emailRedirectTo
                                              (.-origin (.-location js/window))}}))
          (fn [_] (swap! app-state assoc :notice "Check your email for the sign-in link."))))

(defn do-signout! []
  (unwrap (.signOut (.-auth db/client))
          (fn [_]
            (when-let [ch @channel]
              (.removeChannel db/client ch)
              (reset! channel nil))
            (reset! app-state {:view :signin :user-id nil :email nil :email-input ""
                               :notice nil :game nil :hand [] :my-status "normal"
                               :my-seat 0 :player-count 1
                               :selected #{} :code "" :declare? false :maintain? false}))))

(defn gen-code []
  (let [chars "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"]
    (apply str (repeatedly 6 #(rand-nth chars)))))

(defn do-create! []
  (let [code (let [c (:code @app-state)] (if (empty? c) (gen-code) c))]
    (unwrap (.rpc db/client "create_game" (clj->js {:p_short_code code}))
            (fn [game-id] (load-game! game-id)))))

(defn do-join! []
  (unwrap (.rpc db/client "join_game" (clj->js {:p_short_code (:code @app-state)}))
          (fn [game-id] (load-game! game-id))))

(defn do-play! []
  (let [{:keys [game selected declare?]} @app-state]
    (unwrap (.rpc db/client "play_cards"
                  (clj->js {:p_game_id (:id game) :p_cards (vec selected)
                            :p_declare_kadi (boolean declare?)}))
            (fn [_] (swap! app-state assoc :selected #{} :declare? false)))))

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

(defn init-auth! []
  (unwrap (.getSession (.-auth db/client))
          (fn [session]
            (let [user (:user session)]
              (swap! app-state assoc
                     :user-id (:id user) :email (:email user)
                     :view (if user :lobby :signin)))))
  (.onAuthStateChange
   (.-auth db/client)
   (fn [_event session]
     (let [session (js->clj session :keywordize-keys true)
           user (:user session)]
       (if user
         (swap! app-state assoc :user-id (:id user) :email (:email user)
                :view (let [v (:view @app-state)] (if (= v :loading) :lobby v)))
         ;; No session: just show sign-in. NEVER call do-signout! here —
         ;; signOut fires another auth event, and calling it on every null
         ;; session (e.g. INITIAL_SESSION when logged out) is an infinite
         ;; loop that pegs the main thread and freezes the page.
         (swap! app-state assoc :user-id nil :email nil :view :signin))))))

;; -- views (backend class names from game.css) -----------------------------------

(defn layout [title & body]
  [:div
   [:nav [:a {:href "#"} "Kadi"]
    (when (:email @app-state)
      [:span (:email @app-state) " "
       [:a {:href "#" :on-click (fn [e] (.preventDefault e) (do-signout!))} "Sign out"]])]
   (when-let [n (:notice @app-state)]
     [:div.flash.flash-info n])
   (into [:div] (concat [[:h2 {:style {:text-transform "uppercase"}} title]] body))])

(defn signin-view []
  (let [email (:email-input @app-state)]
    [layout "Sign in"
     [:div.card
      [:p "Kadi is a multiplayer card game. Sign in with email; no password."]
      [:div.form-group
       [:label "Email"]
       [:input {:type "email" :placeholder "you@example.com" :value email
                :on-change #(swap! app-state assoc :email-input (-> % .-target .-value))}]]
      [:button.btn.btn-primary {:on-click #(do-signin! (:email-input @app-state))}
       "Send sign-in link"]]]))

(defn lobby-view []
  (let [code (:code @app-state)]
    [layout "Lobby"
     [:div.card
      [:div.form-group
       [:label "Game code (blank creates a new game)"]
       [:input {:type "text" :placeholder "ABC123" :value code
                :on-change #(swap! app-state assoc :code (-> % .-target .-value))}]]
      [:button.btn.btn-primary {:on-click do-create!} "Create"]
      [:button.btn.btn-secondary {:on-click do-join!} "Join"]]]))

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

(defn game-view []
  (let [{:keys [game hand my-status my-seat player-count user-id selected declare? maintain?]} @app-state
        state (:state game)
        my-turn? (= (str (:current_player_id game)) (str user-id))
        effects (or (:effects state) [])
        pending-select? (some #(= (:type %) "select-suit") effects)
        pending-answer? (some #(= (:type %) "awaiting-answer") effects)
        pending-penalty? (some #(= (:type %) "penalty") effects)
        finished? (= (:status game) "finished")]
    [:div.game-content {:class (when (and (not my-turn?) (not finished?)) "is-waiting")}
     [:div.game-state-zone
      [:span.game-code-chip (:short_code game)]
      [:div.hero-card-area
       [:div {:class (str "top-card " (suit-class (:top_card state)))}
        (card-label (:top_card state))]]
      [:p.game-meta
       "Direction: " (:direction state)
       " • Seat " my-seat " of " player-count
       (when (= my-status "kadi") " • Kadi declared")]]
     (when finished?
       [:div.game-finished-banner
        [:h2 "Game over"]
        [:p (if (= (:winner state) user-id) "You won!" "Winner decided.")]
        [:button.btn {:on-click #(swap! app-state assoc :view :lobby)} "Back to lobby"]])
     (for [e effects]
       ^{:key (str (:type e) (:penalty-type e) (:suit e))}
       [:div {:class (str "effect-banner " (effect-class (:type e)))}
        (effect-text e)])
     (when (and (not my-turn?) (not finished?))
       [:div.waiting-label "Waiting for other players…"])
     [:div
      [:h2 {:style {:margin 0}} "Your hand"]
      [:div.hand
       (for [c hand]
         ^{:key c}
         [:div {:class (str "playing-card " (suit-class c)
                            (when (selected c) " selected"))
                :on-click #(swap! app-state update :selected
                                  (fn [s] (if (s c) (disj s c) (conj s c))))}
          (card-label c)])]]
     (when (and my-turn? (not finished?))
       [:div.action-area
        [:div.action-buttons
         (cond
           pending-penalty?
           [:span
            [:button.btn.btn-danger.btn-action-accept {:on-click do-accept!} "Accept penalty"]
            [:span " or block with a matching 2/3 or Ace"]]

           pending-answer?
           [:button.btn.btn-primary.btn-action-block {:on-click do-answer!} "Answer (draw)"]

           :else
           [:span
            [:button.btn.btn-primary.btn-action-block
             {:disabled (empty? selected) :on-click do-play!} "Play"]
            [:button.btn.btn-secondary {:on-click do-draw!} "Draw"]])]
        (when pending-select?
          [:div.suit-picker
           (for [[s g] [["S" "♠"] ["H" "♥"] ["D" "♦"] ["C" "♣"]]]
             ^{:key s} [:button.btn.btn-secondary {:on-click #(do-suit! s)} g])])
        (when (and (= my-status "kadi") (not pending-answer?) (not pending-penalty?))
          [:div.maintain-kadi-section
           [:label.kadi-toggle-inline
            [:input {:type "checkbox" :checked maintain?
                     :on-change #(swap! app-state assoc :maintain?
                                        (-> % .-target .-checked))}]
            [:span.toggle-slider-sm]
            [:span.kadi-toggle-text-sm "Keep Kadi when drawing"]]])
        (when (and (not= my-status "kadi") (seq hand))
          [:label.kadi-toggle-inline
           [:input {:type "checkbox" :checked declare?
                    :on-change #(swap! app-state assoc :declare?
                                       (-> % .-target .-checked))}]
           [:span.toggle-slider-sm]
           [:span.kadi-toggle-text-sm "Declare Kadi on this play"]])])
     [:details [:summary "Debug state"] [:pre (str game)]]]))

(defn root-view []
  (let [{:keys [view]} @app-state]
    (case view
      :loading [:p.loading "Loading…"]
      :signin [signin-view]
      :lobby [lobby-view]
      :game [game-view]
      [:p "Unknown view"])))

;; -- entry --------------------------------------------------------------------

(defonce react-root (atom nil))

(defn ^:dev/after-load start []
  (let [container (.getElementById js/document "app")
        root (or @react-root (reset! react-root (rdom/create-root container)))]
    ;; NOTE: rdom/render takes [root element], not [element container].
    ;; Swapping them fails with "root.render is not a function" and the app
    ;; sits on Loading... forever (caught headless via jsdom, 2026-12-06).
    (rdom/render root [root-view])))

(defn init []
  (set! (.-__kadi_booted js/window) true)
  (when (or (empty? config/supabase-url) (empty? config/supabase-anon-key))
    (swap! app-state assoc :notice "Missing SUPABASE_URL / SUPABASE_ANON_KEY at build time."))
  (init-auth!)
  (start))
