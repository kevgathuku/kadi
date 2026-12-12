# Agent context audit

The audit covers the repository's Markdown entry points, Cursor rule, agent skills and companion templates, architecture plans, specifications, glossary, and generated Graft guidance. The [code and contracts index](README.md) is the way into the current implementation.

| Material | Disposition |
| --- | --- |
| AGENTS, Claude, Copilot, Cursor, Beads skill | One project guide with thin tool-specific entry points. `bd prime` supplies live Beads workflow and handoff rules. |
| Clojure test form placement, portable namespaces, Shadow config keys | [CI invariant check](../scripts/check-repo.bb). It parses test source in both dialects, checks resolved namespace dependencies and checks app and dev Closure define keys. |
| Game effects, legality and visibility | Existing SQL suites and JVM/CLJS regression tests carry executable behavior. Old feature specifications link back to the contracts. |
| State shapes and normalization | Existing [Malli schemas](../src/kadi/schema.cljc), shared game tests and JVM database tests carry the data contracts. |
| SQLite fixture isolation | The fixture and its tests are the operational reference. The instruction to keep tests off the development database remains in the guide. |
| Clojure structural edits, browser REPL setup and authorization boundaries | Kept in the entry guide because these govern tool use before a code check can run. |
| Domain vocabulary and design rationale | Glossary remains available for terminology. Architecture plans, the OpenCode finishing plan, Elixir reference and older feature specifications are marked as design history. |
| Grilling, review, domain modeling, architecture review, MemPalace and setup skills | Keep on demand. They describe tasks involving judgment or tool-specific workflows. Report templates, triage options and issue-tracker adapters remain with the skills that consume them. GitHub product issue operations and Beads task execution remain separate workflows. |
| Graft graph and local Claude Graft skill | Generated navigation resources remain in place. The entry guide only carries the two commands needed to start. Local untracked tooling is outside the patch. |

## Fixed-budget evidence retrieval

Run `python3 scripts/measure-context.py 410346c6ac504dd855bf491b0c324a60f2530220` from the repository root. The script compares the same three files in the same order against 15 pre-specified evidence strings for repository tasks. It counts only exact evidence visible in the first 1,200 whitespace-delimited words. Each ablation removes a single file while keeping the budget fixed.

| Input | Evidence visible |
| --- | ---: |
| Before | 4/15 |
| After | 15/15 |
| After without AGENTS | 10/15 |
| After without code and contracts index | 7/15 |
| After without glossary | 13/15 |

At 400 words the comparison is 1/15 versus 13/15. At 4,000 words it is 8/15 versus 15/15. The five entry point files dropped from 4,695 to 250 whitespace-delimited words. Claude imports the canonical guide, so the file count describes stored prose and does not model each client's prompt assembly.

The eight probes lost without the index locate implementation, tests or design history. The guide uniquely provides five workflow commands and routes. The glossary uniquely provides two game distinctions. This is a deterministic check of evidence availability. It does not measure model accuracy, tokenizer counts, tool use or task completion, and the task set was curated from this repository's audit.

## Executable checks

The clean tree passed the invariant check. A scratch mutation produced five violations by adding a stray `testing` block, introducing tests under `let` and another `deftest`, importing the JVM database namespace into portable code, and replacing a string Closure define key with a symbol. The source mutations were discarded.

The namespace rule checks resolved direct imports of local JVM namespaces. It does not prove that the shared game code is pure. CI still compiles and runs the shared tests under ClojureScript as well as running the JVM tests.
