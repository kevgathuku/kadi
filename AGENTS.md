# Kadi agent guide

Use [the code and contract index](docs/README.md) to choose between the Supabase referee, ClojureScript client, and JVM/SQLite implementation. [CONTEXT.md](CONTEXT.md) defines game terms. For source navigation, run `graft map` once and `graft ask "<symbol or question>" --source` for relevant spans.

Run the checks for the layer you changed. CI runs `bb scripts/check-repo.bb`, `clojure -M:test`, `npm test`, and the [SQL suites](.github/workflows/sql-tests.yml). Keep SQLite tests on fixture-local databases. See [README.md](README.md) for development and REPL setup.

Use the project's clojure-mcp structural edit tools for Clojure changes and `paren_repair` for unbalanced forms. For browser evaluation, attach to the Shadow nREPL, enter `(shadow/repl :app)`, and keep the app open on port 8901.

Use Beads for shared task tracking and durable memory. Run `bd prime` when workflow context is missing. Commit, push, and sync require authorization under the active workflow profile. [Skills](.agents/skills/) are loaded for their specific tasks.
