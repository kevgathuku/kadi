(ns kadi.client.db
  "Supabase client singleton."
  (:require [kadi.client.config :as config]
            ["@supabase/supabase-js" :as sb]))

(defonce client
  (sb/createClient config/supabase-url config/supabase-anon-key))
