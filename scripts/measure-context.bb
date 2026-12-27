(require '[babashka.cli :as cli]
         '[babashka.process :as process]
         '[clojure.string :as str])

(def guide "AGENTS.md")
(def index "docs/README.md")
(def glossary "CONTEXT.md")

(def entrypoints
  [guide "CLAUDE.md" ".github/copilot-instructions.md"
   ".cursor/rules/beads.mdc" ".agents/skills/beads/SKILL.md"])

(def cases
  [["Find the referee tests for move legality" "supabase/tests/referee_legality.sql"]
   ["Find the tests for player visibility" "supabase/tests/referee_rls.sql"]
   ["Find browser RPC and realtime integration" "src/kadi/client/db.cljs"]
   ["Find the canonical Clojure wire shapes" "src/kadi/schema.cljc"]
   ["Find portable play validation tests" "test/kadi/validation_test.cljc"]
   ["Find SQLite fixture tests" "test/kadi/db_test.clj"]
   ["Find the Shadow build config" "shadow-cljs.edn"]
   ["Find the SQL CI workflow" ".github/workflows/sql-tests.yml"]
   ["Find the structural editing tool" "clojure-mcp"]
   ["Find the browser REPL switch" "(shadow/repl :app)"]
   ["Find the source graph lookup command" "graft ask"]
   ["Find the Beads workflow source" "bd prime"]
   ["Distinguish a regular Ace from a penalty block" "2s and 3s may still bypass by rank"]
   ["Name the empty-hand state after an invalid finish" "**Cardless**"]
   ["Find the older implementation rationale" "elixir-liveview-reference.md"]])

(defn read-text [path ref]
  (if ref
    (:out (process/check (process/sh ["git" "show" (str ref ":" path)] {:err :inherit})))
    (slurp path)))

(defn word-window [text budget]
  (let [matcher (re-matcher #"(?U)\S+" text)]
    (loop [words 0, end 0]
      (if (.find matcher)
        (recur (inc words) (if (< words budget) (.end matcher) end))
        {:words words
         :window (if (> words budget) (subs text 0 end) text)}))))

(defn references? [text evidence]
  ;; Match a complete path or command, allowing a Markdown relative path.
  (boolean
   (re-find (re-pattern (str "(?U)(?<![\\w/-])(?:\\.\\./)?"
                             (java.util.regex.Pattern/quote evidence)
                             "(?![\\w/-])"))
            text)))

(defn measure [label texts budget]
  (let [{:keys [words window]} (word-window (str/join "\n" texts) budget)
        hits (mapv (fn [[_ evidence]] (references? window evidence)) cases)]
    (printf "%-24s %2d/%d %5d available words%n"
            label (count (filter true? hits)) (count hits) words)
    hits))

(defn report [baseline budget]
  (let [files [guide index glossary]
        before (mapv #(read-text % baseline) files)
        after (zipmap files (map #(read-text % nil) files))
        results [(measure "Before" before budget)
                 (measure "After" (map after files) budget)
                 (measure "After without guide" (map after [index glossary]) budget)
                 (measure "After without index" (map after [guide glossary]) budget)
                 (measure "After without glossary" (map after [guide index]) budget)]
        entrypoint-words (fn [ref]
                           (reduce + (map #(count (re-seq #"(?U)\S+" (read-text % ref)))
                                          entrypoints)))]
    (println "\nBefore / after / no guide / no index / no glossary")
    (doseq [[[question _] hits] (map vector cases (apply map vector results))]
      (println (str/join " " (map #(if % "+" "-") hits)) question))
    (printf "%nFive entrypoint files: %d → %d whitespace-delimited words%n"
            (entrypoint-words baseline) (entrypoint-words nil))))

(def usage "Usage: bb scripts/measure-context.bb BASELINE [--budget WORDS]")

(let [{:keys [opts args]} (cli/parse-args
                           *command-line-args*
                           {:spec {:budget {:coerce :long :default 1200}
                                   :help {:coerce :boolean :alias :h}}
                            :restrict true})
      {:keys [budget help]} opts]
  (cond
    help (println usage)
    (or (not= 1 (count args)) (not (pos? budget)))
    (do (binding [*out* *err*]
          (println usage)
          (println "Supply one Git baseline ref and a positive word budget."))
        (System/exit 2))
    :else (report (first args) budget)))
