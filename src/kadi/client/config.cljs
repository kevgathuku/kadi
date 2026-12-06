(ns kadi.client.config
  "Build-time config, baked in via :closure-defines in shadow-cljs.edn.
   Both values are public-safe by design (the publishable key ships in
   every client bundle; RLS is the real boundary). See .env.example.")

(goog-define SUPABASE_URL "")
(goog-define SUPABASE_ANON_KEY "")

(def supabase-url SUPABASE_URL)
(def supabase-anon-key SUPABASE_ANON_KEY)
