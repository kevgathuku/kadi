(require '[babashka.fs :as fs]
         '[babashka.process :as process]
         '[clojure.edn :as edn]
         '[clojure.string :as str]
         '[edamame.core :as reader])

(def portable-namespaces '#{kadi.cards kadi.game kadi.schema kadi.validation})
(def test-namespaces '#{clojure.test cljs.test})

(defn location [file position message]
  (str file ":" (:row position) ":" (:col position) ": " message))

(defn top-level-positions [forms]
  (into #{} (map #(select-keys (meta %) [:row :col]))
        (mapcat #(if (and (seq? %) (= 'do (first %)))
                   (tree-seq (fn [form] (and (seq? form) (= 'do (first form)))) rest %)
                   [%])
                forms)))

(defn test-shape-errors [{:keys [var-definitions var-usages]}]
  (let [tests (filter :test var-definitions)
        positions (fn [file lang]
                    (top-level-positions
                     (reader/parse-string-all
                      (slurp file)
                      {:all true :read-cond :allow :features #{(or lang :clj)}
                       :auto-resolve (constantly 'lint)})))]
    (concat
     (for [[[file lang] definitions] (group-by (juxt :filename :lang) tests)
           :let [top-level (positions file lang)]
           test definitions
           :when (not (top-level (select-keys test [:row :col])))]
       (location file test (str "deftest must be top-level: " (:name test))))
     (for [{:keys [filename to name arity from-var from lang] :as usage} var-usages
           :when (and (str/starts-with? filename "test/") arity
                      (test-namespaces to) (= 'testing name)
                      (not-any? #(and (= from (:ns %)) (= from-var (:name %))
                                      (= filename (:filename %)) (= lang (:lang %)))
                                tests))]
       (location filename usage "testing must be inside deftest")))))

(defn portability-errors [{:keys [namespace-definitions namespace-usages]}]
  (let [jvm-only (into #{} (comp (filter #(and (str/starts-with? (:filename %) "src/")
                                               (str/ends-with? (:filename %) ".clj")))
                                 (map :name)) namespace-definitions)]
    (for [{:keys [filename from to] :as usage} namespace-usages
          :when (and (portable-namespaces from) (jvm-only to))]
      (location filename usage (str from " depends on JVM-only namespace " to)))))

(defn closure-define-errors []
  (let [file "shadow-cljs.edn"
        app (get-in (edn/read-string (slurp file)) [:builds :app])]
    (for [profile [[:closure-defines] [:dev :closure-defines]]
          key (keys (get-in app profile))
          :when (not (string? key))]
      (str file ": " (pr-str profile) " key must be a string: " key))))

(let [{:keys [exit out]} (process/sh ["clojure" "-M:lint" "--cache" "false" "--config"
                                     "{:output {:format :edn :analysis true}}"]
                                    {:err :inherit})]
  (when-not (#{0 2 3} exit)
    (binding [*out* *err*] (println out))
    (System/exit exit))
  (let [{:keys [analysis findings]} (edn/read-string out)
        _ (when-not (map? analysis)
            (throw (ex-info "clj-kondo did not return analysis" {})))
        errors (distinct (concat
                          (for [{:keys [filename message level] :as finding} findings
                                :when (= :error level)]
                            (location filename finding message))
                          (test-shape-errors analysis)
                          (portability-errors analysis)
                          (closure-define-errors)))]
    (doseq [{:keys [filename message level] :as finding} findings
            :when (= :warning level)]
      (println (location filename finding (str "warning: " message))))
    (doseq [error errors] (binding [*out* *err*] (println error)))
    (println (str (count errors) " repository invariant violations"))
    (System/exit (if (seq errors) 1 0))))
