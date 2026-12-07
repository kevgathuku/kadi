<!-- graft:start -->
## Graft — repo context graph

This repo is indexed in `graft/`: small linked markdown nodes that explain each
system and carry exact file:line spans, kept in sync with the code through git.

For ANY task here — understanding how something works, finding where code lives,
or scoping a change — get context from the graph before grepping or opening
source files. Re-ask freely (it's cheap) and reuse literal identifiers you
already have (symbol, error string, file name) as the query. New to this repo?
Run `graft map` first — a token-budgeted orientation (dir clusters, hubs,
hotspots), no LLM, no key.

- Run `graft ask "<your question>" --source` → ranked nodes with the relevant
  code spans inlined (each hit's ≤8-line crux by default; `--full` for whole
  definitions when the crux isn't enough). Match the tool to the task shape:
  for understanding or editing, the top node IS the answer — cite its
  `covers:` file:line spans and edit straight from `--source`. For
  exhaustive tasks ("every occurrence / every caller of this pattern"), ranked
  results are top-N, not complete — run `graft grep "<literal>"` instead
  (exhaustive over indexed files, grouped by enclosing symbol), falling back
  to raw `grep -rn` only for unindexed files.
- `graft skeleton <file>` → every definition's signature + span, ~10× cheaper
  than reading the file; use it to skim an API surface.
- `graft callers <symbol>` gives precomputed, exact edges — who calls this.
  Add `--direction out` for what it calls, or `--depth N` to walk
  transitively for the full blast radius. For structural questions, skip
  ranking and use this directly.
- Or browse: `graft/INDEX.md` lists every node; follow the links.
- Monorepos and folders of multiple repos rank fairly across sub-projects —
  hits carry `[scope/]` labels naming which one they're from. Narrow with
  `graft ask "<task>" --in <scope>/` once you know where you're working.

If a returned span is truncated ("+N more lines"), open the file at that exact
range before finalizing. Only open source files when a node genuinely lacks a
needed detail, and then at the exact file:line the node points to — never
re-read whole files.

After big code changes, refresh the graph with `graft build` (deterministic,
no API key, $0).
<!-- graft:end -->

# Agent Guidelines

This file provides guidance when working with code in this repository.

## Project Overview

Kadi is a multiplayer online card game built with Clojure, focused on implementing "Poker" (a card game popular in Kenya, also known as "Kadi"). This is a rewrite from a previous Elixir/Phoenix implementation - see `docs/CLOJURE_BOOTSTRAP_BRIEF.md` for the complete game specification and lessons learned.

### Core Architecture

```
Game state is a pure value (immutable map).
State transitions are pure functions: (state, action) -> state
Side effects (persistence, broadcasting) happen at the edges.
```

## Development Commands

### Setup

```bash
clj -P                    # Download dependencies
clj -M:dev -m kadi.db     # Initialize database (creates kadi.db)
```

### Running the Application

```bash
clj -M:run                # Start server at localhost:3000
clj -M:repl               # Start REPL with nREPL for editor connection
```

### Frontend Development (ClojureScript + shadow-cljs)

```bash
npm install               # Install JS deps (supabase-js, react)
npx shadow-cljs watch app # Builds, serves public/ on :8901, hot-reloads
```

Open http://localhost:8901/#/ — the bare URL serves the app directly
(`:dev-http` in `shadow-cljs.edn`; :8901 because a local nginx owns
:8080). Prefer `/#/` over `/index.html` — the hash router reads the
fragment immediately, and deep links like `/#/games/5CD5SX` work on
refresh. The app needs `SUPABASE_URL`/`SUPABASE_ANON_KEY` baked at
compile time via `:closure-defines` in `shadow-cljs.edn` (public-safe
values; RLS is the boundary). `npm test` runs the shared
`kadi.game`/`kadi.validation` suites under Node.

### Testing

```bash
clj -M:test               # Run all tests with Kaocha
clj -M:test --focus :unit # Run specific test suite
```

### REPL Development

```clojure
;; In REPL
(require '[kadi.core :as core])
(require '[kadi.game :as game])
(require '[kadi.db :as db])
(require '[kadi.auth :as auth])

;; Initialize DB
(db/init!)

;; Create and manipulate game state (pure functions)
(def g (game/new-game {:id 1 :short-code "TEST"}))
(def g (game/add-player g {:id 1 :name "Alice"}))
(def g (game/add-player g {:id 2 :name "Bob"}))
(def g (game/start-game g {}))

;; Apply actions
(game/apply-action g {:type :play-cards :player-id 1 :cards [...]})

;; Auth flow (in dev mode, prints link to console)
(def token (auth/create-signin-token! "test@example.com"))
(auth/send-signin-email! {:email "test@example.com" :token token})
;; Click link or call: (auth/verify-token! token)
```

### Clojure REPL Evaluation

The command `clj-nrepl-eval` is installed on your path for evaluating Clojure code via nREPL.

**Discover nREPL servers:**

`clj-nrepl-eval --discover-ports`

**Evaluate code:**

`clj-nrepl-eval -p <port> "<clojure-code>"`

With timeout (milliseconds)

`clj-nrepl-eval -p <port> --timeout 5000 "<clojure-code>"`

The REPL session persists between evaluations - namespaces and state are maintained.
Always use `:reload` when requiring namespaces to pick up changes.

# Clojure Structural Editing

Route ALL `.clj`/`.cljs` edits through the `clojure-mcp` MCP server (`:cli-assist`
profile: `clojure_edit`, `clojure_edit_replace_sexp`, `clojure_eval`,
`paren_repair`). These edit by form/symbol, not text spans, so parens
can't break. Use plain file editing only for non-Clojure files.

- Whole form: `clojure_edit` with `file_path`, `form_identifier` (symbol
  name), `form_type` (`defn`/`def`/etc.), `operation` (`replace` /
  `insert_before` / `insert_after`), `content` (new form).
- Inner sexp: `clojure_edit_replace_sexp` with `file_path`, `match_form`,
  `new_form` — no line numbers, no old-text matching. Both forms must be
  complete, parseable Clojure. Both tools auto-format with cljfmt and
  print a diff on success. `insert_before`/`insert_after` leave the
  anchor form duplicated — clean up the leftover after use.
- Verify by evaluating: `clojure_eval` against the project's nREPL
  (`clj-nrepl-eval -p <port> "..."` is the shell fallback).

### CLJS REPL (frontend namespaces)

`kadi.client.*` compiles to JavaScript only — the JVM REPL can't see it.
To evaluate in the browser:
1. `npx shadow-cljs watch app` — the log prints
   `nREPL server started on port <PORT>`.
2. `clojure_eval` on that port: first call `(shadow/repl :app)` to jack
   into the browser build.
3. The page must be open at `http://localhost:8901/#/` — shadow needs a
   live JS runtime (`No available JS runtime` means the page isn't loaded).
4. Now `clojure_eval` runs in the browser: inspect `@app-state`, call
   `kadi.client.app` fns, check `kadi.game/play-view` output against
   real data. This is how the `:zones/hands` vs `[:zones :hands]` key
   bug was found — REPL inspection beats guessing.

Gotchas (full set in mempal `cards` wing):
- shadow `:closure-defines` keys MUST be strings — symbol keys get
  `comp/munge`d (`/` → `_SLASH_`) and silently never match.
- Kill stale shadow servers before starting a watcher
  (`pkill -9 -f shadow-cljs`); two watchers fight over ports/cache and
  produce phantom 404s and stale bundles.
- `rdom/render` takes `[root element]`, not `[element container]`.

Setup: project entry lives in `.pi/mcp.json`
(`pi mcp add -l clojure-mcp --exposure direct -- clojure -Tmcp start
:config-profile :cli-assist`); it loads once the project is trusted.
A matching global entry exists as fallback until then.

Safety valve: the command `clj-paren-repair` is installed on your path.

Examples:
`clj-paren-repair <files>`
`clj-paren-repair path/to/file1.clj path/to/file2.clj path/to/file3.clj`

**IMPORTANT:** Do NOT try to manually repair parenthesis errors.
If you encounter unbalanced delimiters, run `clj-paren-repair` on the file
instead of attempting to fix them yourself. If the tool doesn't work,
report to the user that they need to fix the delimiter error manually.

The tool automatically formats files with cljfmt when it processes them.

## Architecture

### Pure Game Logic (No Side Effects)

**`kadi.game`** - Core game state and transitions:
- `new-game`, `add-player`, `start-game`
- `apply-action` multimethod for all state transitions
- All functions are pure: `(state, action) -> state`

**`kadi.cards`** - Card representation and utilities:
- Card predicates: `ace?`, `king?`, `jack?`, `question-card?`, `penalty-card?`
- Matching: `matches-suit?`, `matches-rank?`, `matches?`
- Deck creation and shuffling

**`kadi.validation`** - Play validation (pure):
- `validate-play` returns `{:valid? bool :reason string}`
- All game rules encoded here

### Side Effects (At The Edges)

**`kadi.db`** - SQLite persistence:
- Game CRUD operations
- Event sourcing with `append-event!` and `get-events`
- Player management
- Auth token management for sign-in

**`kadi.auth`** - Username-or-email authentication:
- Sign in with email or username; magic link always goes to email
- Token generation and validation
- Session helpers
- No passwords - magic link sign-in only

**`kadi.views`** - Server-rendered HTML with Hiccup:
- All pages rendered on server
- HTMX for partial updates without full page reloads
- Layout with flash messages and session state

**`kadi.server`** / **`kadi.handlers`** - HTTP handlers:
- Ring + Reitit for routing
- Session cookies for authentication
- HTML responses (not JSON API)

## Database

SQLite with INTEGER primary keys (not UUIDs). Database file: `kadi.db`

**Tables:**
- `games` - state (JSON), state_sequence (links to last event)
- `players` - name (username, unique), email (no password - magic link auth only)
- `auth_tokens` - email magic link tokens (expires_at, used flag)
- `game_players` - authorization (who can access which game)
- `game_events` - event sourcing (sequence_number, event_type, event_data)

```bash
# View database
sqlite3 kadi.db ".tables"
sqlite3 kadi.db "SELECT id, short_code, state_sequence FROM games"
sqlite3 kadi.db "SELECT json_extract(state, '$.status') FROM games"
```

## Key Design Decisions

### From Elixir Lessons Learned

1. **Pure state transitions** - Unlike Elixir version where state changes were scattered across Ecto changesets, all transitions go through `apply-action`

2. **Event sourcing built-in** - `game_events` table stores all actions; `state_sequence` tracks which event the current state was derived from

3. **Single source of truth** - No duplicate columns; status lives only in state JSON, queried via `json_extract()`

4. **SQLite for simplicity** - Single file, embedded, zero config

5. **INTEGER IDs** - Simpler than UUIDs, SQLite INTEGER is already 64-bit

### Game Rules Quick Reference

| Rank | Match Rule | Combo | Effect | Can Start |
|------|------------|-------|--------|-----------|
| 2 | Suit/Rank | Yes | Draw 2 penalty | No |
| 3 | Suit/Rank | Yes | Draw 3 penalty | No |
| 4-7,9,10 | Suit/Rank | Yes | None | Yes |
| 8 | Suit/Rank | Q,8 | Question | Yes |
| J | Suit/Rank | J | Skip N | No |
| Q | Suit/Rank | Q,8 | Question | Yes |
| K | Suit/Rank | No | Reverse | Yes |
| A | Always | A | Suit select | Yes |

See `docs/CLOJURE_BOOTSTRAP_BRIEF.md` for complete rules.

## Testing Strategy

Tests that touch the database must use an isolated fixture-local file
(`test-<namespace>.db` with `:each` setup/teardown that deletes,
re-initialises, and removes it — see `test/kadi/db_test.clj`), never the
dev `kadi.db`. Pure namespaces need no setup; stub DB access with
`with-redefs` where possible.

Pure game-logic tests need no database setup:
```clojure
(deftest play-king-reverses-direction
  (let [game (make-test-game)
        result (game/apply-action game {:type :play-cards
                                        :player-id 1
                                        :cards [king]})]
    (is (= :counter-clockwise (:direction result)))))
```

Every `testing` block must live inside a `deftest`, and every `deftest`
must be a top-level form. A stray top-level `testing` executes its body
(including DB writes) at namespace load time with its assertions invisible
to the runner; a dropped paren can nest whole deftests inside another test
body where the runner silently skips them. If assertion counts drop
unexpectedly, verify with: count vars carrying `:test` metadata, e.g.
`(count (filter (comp :test meta) (vals (ns-interns 'kadi.db-test))))`.

## Development Guidelines

### Code Changes

- Default to TDD when fixing bugs — write a failing test first, then fix
- Game logic changes go in `kadi.game` or `kadi.validation`
- Keep side effects in `kadi.db` and `kadi.handlers`
- Run tests after changes: `clj -M:test`
- All state transitions must go through `apply-action`
- All `.clj` edits go through `clojure_edit` / `clojure_edit_replace_sexp`
  (see Clojure Structural Editing above), never plain text editing
- Pure namespaces (`cards`, `validation`, `schema`, `game`) are `.cljc`,
  shared by the JVM server and the ClojureScript client; keep them free
  of platform interop (use `schema/now`, reader conditionals only at the edges)

### Adding New Card Effects

1. Add predicate to `kadi.cards` if needed
2. Add validation rule to `kadi.validation`
3. Add effect handling to `apply-card-effects` in `kadi.game`
4. Add tests in `test/kadi/game_test.clj`

## Previous Implementation

The Elixir/Phoenix implementation is preserved at:
- Tag: `v1.0-elixir`
- Branch: `archive/elixir-implementation`

```bash
# View old implementation
git show v1.0-elixir:lib/kadi/games/play_validator.ex
```

## Agent skills

### Issue tracker

Issues live in GitHub Issues via `gh`. See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context: `CONTEXT.md` + `docs/adr/` at the repo root (ADRs created lazily; none yet). See `docs/agents/domain.md`.

<!-- BEGIN BEADS INTEGRATION v:1 profile:minimal hash:46cd31e7 -->
## Beads Issue Tracker

This project uses **bd (beads)** for issue tracking. Run `bd prime` to see full workflow context and commands.

### Quick Reference

```bash
bd ready              # Find available work
bd show <id>          # View issue details
bd update <id> --claim  # Claim work
bd close <id>         # Complete work
```

### Rules

- Use `bd` for ALL task tracking — do NOT use TodoWrite, TaskCreate, or markdown TODO lists
- Run `bd prime` for detailed command reference and session close protocol
- Use `bd remember` for persistent knowledge — do NOT use MEMORY.md files

**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md for details and anti-patterns.

## Agent Context Profiles

The managed Beads block is task-tracking guidance, not permission to override repository, user, or orchestrator instructions.

- **Conservative (default)**: Use `bd` for task tracking. Do not run git commits, git pushes, or Dolt remote sync unless explicitly asked. At handoff, report changed files, validation, and suggested next commands.
- **Minimal**: Keep tool instruction files as pointers to `bd prime`; use the same conservative git policy unless active instructions say otherwise.
- **Team-maintainer**: Only when the repository explicitly opts in, agents may close beads, run quality gates, commit, and push as part of session close. A current "do not commit" or "do not push" instruction still wins.

## Session Completion

This protocol applies when ending a Beads implementation workflow. It is subordinate to explicit user, repository, and orchestrator instructions.

1. **File issues for remaining work** - Create beads for anything that needs follow-up
2. **Run quality gates** (if code changed) - Tests, linters, builds
3. **Update issue status** - Close finished work, update in-progress items
4. **Handle git/sync by active profile**:
   ```bash
   # Conservative/minimal/default: report status and proposed commands; wait for approval.
   git status

   # Team-maintainer opt-in only, unless current instructions forbid it:
   git pull --rebase
   bd dolt push
   git push
   git status
   ```
5. **Hand off** - Summarize changes, validation, issue status, and any blocked sync/commit/push step

**Critical rules:**
- Explicit user or orchestrator instructions override this Beads block.
- Do not commit or push without clear authority from the active profile or the current user request.
- If a required sync or push is blocked, stop and report the exact command and error.
<!-- END BEADS INTEGRATION -->

<!-- BEGIN BEADS CODEX SETUP: generated by bd setup codex -->
## Beads Issue Tracker

Use Beads (`bd`) for durable task tracking in repositories that include it. Use the `beads` skill at `.agents/skills/beads/SKILL.md` (project install) or `~/.agents/skills/beads/SKILL.md` (global install) for Beads workflow guidance, then use the `bd` CLI for issue operations.

### Quick Reference

```bash
bd ready                # Find available work
bd show <id>            # View issue details
bd update <id> --claim  # Claim work
bd close <id>           # Complete work
bd prime                # Refresh Beads context
```

### Rules

- Use `bd` for all task tracking; do not create markdown TODO lists.
- Run `bd prime` when Beads context is missing or stale. Codex 0.129.0+ can load Beads context automatically through native hooks; use `/hooks` to inspect or toggle them.
- Keep persistent project memory in Beads via `bd remember`; do not create ad hoc memory files.

**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md for details and anti-patterns.
<!-- END BEADS CODEX SETUP -->
