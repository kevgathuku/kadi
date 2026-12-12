"""Measure exact evidence a reader can reach in the entrypoint text."""
import argparse
from pathlib import Path
import re
import subprocess

ENTRYPOINTS = ("AGENTS.md", "CLAUDE.md", ".github/copilot-instructions.md",
               ".cursor/rules/beads.mdc", ".agents/skills/beads/SKILL.md")
GUIDE, INDEX, GLOSSARY = "AGENTS.md", "docs/README.md", "CONTEXT.md"
CASES = (
    ("Find the referee tests for move legality", "supabase/tests/referee_legality.sql"),
    ("Find the tests for player visibility", "supabase/tests/referee_rls.sql"),
    ("Find browser RPC and realtime integration", "src/kadi/client/db.cljs"),
    ("Find the canonical Clojure wire shapes", "src/kadi/schema.cljc"),
    ("Find portable play validation tests", "test/kadi/validation_test.cljc"),
    ("Find SQLite fixture tests", "test/kadi/db_test.clj"),
    ("Find the Shadow build config", "shadow-cljs.edn"),
    ("Find the SQL CI workflow", ".github/workflows/sql-tests.yml"),
    ("Find the structural editing tool", "clojure-mcp"),
    ("Find the browser REPL switch", "(shadow/repl :app)"),
    ("Find the source graph lookup command", "graft ask"),
    ("Find the Beads workflow source", "bd prime"),
    ("Distinguish a regular Ace from a penalty block",
     "2s and 3s may still bypass by rank"),
    ("Name the empty-hand state after an invalid finish", "**Cardless**"),
    ("Find the older implementation rationale", "elixir-liveview-reference.md"),
)


def read(path, ref):
    if ref:
        return subprocess.check_output(["git", "show", f"{ref}:{path}"], text=True)
    return Path(path).read_text()


def references(text, needle):
    # Older guidance may spell a path without its extension or as part of a URL.
    # Require the actual filename or command, bounded by punctuation or whitespace.
    return re.search(r"(?<![\w/-])(?:\.\./)?" + re.escape(needle) + r"(?![\w/-])", text)


def run(label, files, budget, ref=None):
    text = "\n".join(read(file, ref) for file in files)
    matches = list(re.finditer(r"\S+", text))
    window = text[:matches[budget - 1].end()] if len(matches) > budget else text
    hits = [bool(references(window, needle)) for _, needle in CASES]
    print(f"{label:<24} {sum(hits):2}/{len(hits)} {len(matches):5} available words")
    return hits


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("baseline", help="Git ref with the previous entrypoints")
parser.add_argument("--budget", type=int, default=1200)
args = parser.parse_args()
if args.budget < 1:
    parser.error("--budget must be positive")

files = (GUIDE, INDEX, GLOSSARY)
results = [
    run("Before", files, args.budget, args.baseline),
    run("After", files, args.budget),
    run("After without guide", (INDEX, GLOSSARY), args.budget),
    run("After without index", (GUIDE, GLOSSARY), args.budget),
    run("After without glossary", (GUIDE, INDEX), args.budget),
]
print("\nBefore / after / no guide / no index / no glossary")
for index, (question, _) in enumerate(CASES):
    print(" ".join("+" if hits[index] else "-" for hits in results), question)
before, after = (sum(len(read(path, ref).split()) for path in ENTRYPOINTS)
                 for ref in (args.baseline, None))
print(f"\nFive entrypoint files: {before} → {after} whitespace-delimited words")
