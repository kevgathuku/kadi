(ns kadi.build-hooks
  "Build-time config gate: fails the build if required :closure-defines
   are missing or blank, instead of shipping a dead app that sits on
   \"Loading...\" forever (createClient throws on empty values at load).
   Runs in the :configure stage, before any compilation."
  (:require [clojure.string :as str]))

(def required-defines
  {"kadi.client.config.SUPABASE_URL"     "Supabase project URL"
   "kadi.client.config.SUPABASE_ANON_KEY" "Supabase publishable anon key"})

(defn- effective-defines
  "Closure defines visible to the build. Checks both the raw build config
   and the resolved compiler options (keys may be strings or symbols)."
  [state]
  (into {}
        (map (fn [[k v]] [(str k) v]))
        (merge (get-in state [:config :closure-defines])
               (get-in state [:compiler-options :closure-defines]))))

(defn check-config
  "Hook fn: (check-config state) -> state. Throws on missing config.
   Stage metadata wires it into :configure (before any compilation)."
  {:shadow.build/stage :configure}
  [state]
  (let [defs (effective-defines state)
        missing (remove (fn [[k _]] (let [v (get defs k)]
                                     (and (string? v) (not (str/blank? v)))))
                        required-defines)]
    (when (seq missing)
      (throw (ex-info (str "Missing build config: "
                           (str/join ", " (map key missing))
                           ". Set :closure-defines in shadow-cljs.edn.")
                      {:missing (mapv key missing)}))))
  state)
