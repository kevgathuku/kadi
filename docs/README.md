# Kadi code and contracts

| Question | Source |
| --- | --- |
| Who authorizes a browser move, handles turn legality or decides Kadi finishing? | [Supabase referee migrations](../supabase/migrations/) and [SQL flow tests](../supabase/tests/referee_flows.sql), [legality tests](../supabase/tests/referee_legality.sql), and [effects tests](../supabase/tests/referee_effects.sql) |
| What can a player see or update? | [SQL RLS tests](../supabase/tests/referee_rls.sql) and [consumer tests](../supabase/tests/referee_consumers.sql) |
| Where does the ClojureScript browser UI issue RPCs and consume realtime state? | [Client app](../src/kadi/client/app.cljs) and [client database adapter](../src/kadi/client/db.cljs) |
| Where are shared card rules and turn transitions exercised? | [Game tests](../test/kadi/game_test.cljc) and [play validation tests](../test/kadi/validation_test.cljc) |
| What are the Clojure game state shapes and normalization rules? | [Malli schemas](../src/kadi/schema.cljc) and [game tests](../test/kadi/game_test.cljc) |
| What exercises SQLite event replay and fixture database isolation? | [JVM database tests](../test/kadi/db_test.clj) |
| Where are cross-platform test targets and frontend configuration defined? | [Shadow CLJS config](../shadow-cljs.edn) and [Clojure CI](../.github/workflows/clojure.yml) |

[Domain language](../CONTEXT.md) provides the terms used in design discussions. Check the relevant tests before changing a rule: the SQL referee and JVM game have separate implementations.

## Design history

- [Elixir reference](elixir-liveview-reference.md) and [Clojure bootstrap brief](CLOJURE_BOOTSTRAP_BRIEF.md) explain the migration.
- [Hybrid UI plan](ARCHITECTURE_PLAN.md), [multi-game proposal](multi-game-architecture.md), and [gap analysis](gap-analysis.md) capture prior alternatives and open design questions.
- [Historical rules and implementation notes](historical-specs.md) index the original specifications.
- [Malli normalization](malli-normalization.md) and [SQLite fixture investigation](test-database-isolation.md) record earlier decisions. Use the contracts above to verify current behavior.
