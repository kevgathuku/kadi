(ns kadi.client.app
  "Kadi browser client: magic-link auth, lobby, live game view.
   The SQL referee (cards-qxk.1) is the authority; this UI renders the
   subscribed state and forwards moves. Shared rules live in kadi.game
   (cards-qxk.2); client-side prediction is a later step, not this one."
  (:require [reagent.core :as r]
            [reagent.dom.client :as rdom]
            [kadi.client.config :as config]
            [kadi.client.db :as db]))

(defonce app-state
  (r/atom {:view :loading :user-id nil :email nil :email-input ""
           :notice nil :game nil :hand [] :selected #{} :code ""}))

(defonce channel (atom nil))

;; -- supabase helpers ------------------------------------------------------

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
  "Refetch the game row and our hand (RLS returns only what we may see)."
  [game-id]
  (unwrap (-> db/client (.from "games") (.select "*") (.eq "id" game-id) (.single))
          (fn [game]
            (swap! app-state assoc :game game)
            (unwrap (-> db/client (.from "hands") (.select "cards")
                        (.eq "game_id" game-id) (.single))
                    (fn [row] (swap! app-state assoc :hand (:cards row)))))))

(defn subscribe-game!
  "One channel per game: any new event refetches. RLS filters the frames,
   so a subscriber only ever receives rows it could already read."
  [game-id]
  (when-let [ch @channel]
    (.removeChannel db/client ch))
  (let [ch (-> db/client
               (.channel (str "game-" game-id))
               (.on "postgres_changes"
                    (clj->js {:event "INSERT" :schema "public"
                              :table "game_events"
                              :filter (str "game_id=eq." game-id)})
                    (fn [_payload] (refresh-game! game-id)))
               (.subscribe))]
    (reset! channel ch)))

(defn load-game! [game-id]
  (refresh-game! game-id)
  (subscribe-game! game-id)
  (swap! app-state assoc :view :game :selected #{}))

;; -- actions ----------------------------------------------------------------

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
                               :notice nil :game nil :hand [] :selected #{} :code ""}))))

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
  (let [{:keys [game selected]} @app-state]
    (unwrap (.rpc db/client "play_cards"
                  (clj->js {:p_game_id (:id game) :p_cards (vec selected)}))
            (fn [_] (swap! app-state assoc :selected #{})))))

(defn do-draw! []
  (unwrap (.rpc db/client "draw_card" (clj->js {:p_game_id (:id (:game @app-state))}))
          (fn [_] nil)))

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
          (fn [data]
            (let [user (:user data)]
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
         (do-signout!))))))

;; -- views --------------------------------------------------------------------

(defn signin-view []
  (let [email (:email-input @app-state)]
    [:div
     [:h2 "Sign in to Kadi"]
     [:p "Magic link — no password."]
     [:input {:type "email" :placeholder "you@example.com" :value email
              :on-change #(swap! app-state assoc :email-input (-> % .-target .-value))}]
     [:button {:on-click #(do-signin! (:email-input @app-state))} "Send link"]]))

(defn lobby-view []
  (let [code (:code @app-state)]
    [:div
     [:h2 "Lobby"]
     [:p "Signed in as " (:email @app-state)
      " " [:button {:on-click do-signout!} "Sign out"]]
     [:div
      [:input {:placeholder "Game code (blank = new)" :value code
               :on-change #(swap! app-state assoc :code (-> % .-target .-value))}]
      [:button {:on-click do-create!} "Create"]
      [:button {:on-click do-join!} "Join"]]]))

(defn effect-text [e]
  (let [{:keys [type penalty-type suit]} e]
    (cond
      (= type "penalty") (str "Penalty: draw " (if (= penalty-type "two") 2 3))
      (= type "awaiting-answer") "Question: answer by drawing"
      (= type "select-suit") "Ace played: choose a suit"
      (= type "suit-selected") (str "Suit: " suit)
      :else type)))

(defn game-view []
  (let [{:keys [game hand selected user-id]} @app-state
        state (:state game)
        my-turn? (= (:current_player_id game) user-id)
        effects (or (:effects state) [])
        pending-select? (some #(= (:type %) "select-suit") effects)
        pending-answer? (some #(= (:type %) "awaiting-answer") effects)
        pending-penalty? (some #(= (:type %) "penalty") effects)]
    [:div
     [:h2 "Game " (:short_code game)]
     [:p "Top card: " [:strong (:top_card state)]
      " | Direction: " (:direction state)
      " | " (if my-turn? "YOUR TURN" "waiting…")]
     (when (seq effects)
       [:ul (for [e effects] ^{:key (str (:type e) (:penalty-type e) (:suit e))}
              [:li (effect-text e)])])
     [:div
      [:h3 "Your hand"]
      (for [c hand]
        ^{:key c}
        [:button {:style {:font-weight (if (selected c) "bold" "normal")}
                 :on-click #(swap! app-state update :selected
                                   (fn [s] (if (s c) (disj s c) (conj s c))))}
         c])]
     [:div
      (when (and my-turn? (not pending-answer?) (not pending-penalty?))
        [:span
         [:button {:disabled (empty? selected) :on-click do-play!} "Play"]
         [:button {:on-click do-draw!} "Draw"]])
      (when (and my-turn? pending-penalty?)
        [:span
         [:button {:on-click do-accept!} "Accept penalty"]
         [:span " (or block with a matching 2/3 or Ace)"]])
      (when (and my-turn? pending-answer?)
        [:button {:on-click do-answer!} "Answer (draw)"])
      (when pending-select?
        [:span "Suit: "
         (for [s ["S" "H" "D" "C"]]
           ^{:key s} [:button {:on-click #(do-suit! s)} s])])]
     [:details [:summary "Debug state"] [:pre (str game)]]]))

(defn root []
  (let [{:keys [view notice]} @app-state]
    [:div.app
     (when notice [:div.notice notice])
     (case view
       :loading [:p "Loading…"]
       :signin [signin-view]
       :lobby [lobby-view]
       :game [game-view]
       [:p "Unknown view"])]))

;; -- entry --------------------------------------------------------------------

(defn ^:dev/after-load start []
  (rdom/render [root] (.getElementById js/document "app")))

(defn init []
  (when (or (empty? config/supabase-url) (empty? config/supabase-anon-key))
    (swap! app-state assoc :notice "Missing SUPABASE_URL / SUPABASE_ANON_KEY at build time."))
  (init-auth!)
  (start))
