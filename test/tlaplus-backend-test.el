;;; tlaplus-backend-test.el --- Tests for tlaplus-backend  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-backend)
(require 'tlaplus-tlc)
(require 'tlaplus-mode)
(require 'tlaplus-flymake)
(require 'tlaplus-pcal)

(defmacro tlaplus-backend-test-with-programs (dir programs &rest body)
  "Run BODY with fake executables PROGRAMS on `exec-path' in DIR.
PROGRAMS is a list of (NAME SCRIPT) where SCRIPT is a shell script body."
  (declare (indent 2) (debug t))
  `(tlaplus-test-with-temp-dir ,dir
     (dolist (p ,programs)
       (let ((file (expand-file-name (car p) ,dir)))
         (write-region (concat "#!/bin/sh\n" (cadr p)) nil file)
         (set-file-modes file #o755)))
     (let ((exec-path (cons ,dir exec-path))
           (tlaplus-tools-jar nil)
           (tlaplus-use-nix nil))
       ,@body)))

;;;; Registry

(ert-deftest tlaplus-backend-test-registry ()
  (should (memq 'tlc (tlaplus-checker-names)))
  (should (memq 'tla-rs (tlaplus-checker-names)))
  (should (eq (tlaplus-checker-tool (tlaplus-checker-get 'tla-rs)) 'tla-rs))
  (should (eq (tlaplus-checker-name (tlaplus-checker-get)) tlaplus-checker))
  (should-error (tlaplus-checker-get 'no-such-checker) :type 'user-error)
  (should (eq (tlaplus-parser-tool (tlaplus-parser-get 'sany)) 'sany))
  (should-error (tlaplus-parser-get 'no-such-parser) :type 'user-error))

(ert-deftest tlaplus-backend-test-safe-locals ()
  (should (safe-local-variable-p 'tlaplus-checker 'tla-rs))
  (should-not (safe-local-variable-p 'tlaplus-checker 'evil))
  (should-not (safe-local-variable-p 'tlaplus-checker "tla-rs"))
  (should (safe-local-variable-p 'tlaplus-parser 'sany))
  (should-not (safe-local-variable-p 'tlaplus-parser 'evil)))

;;;; Invocations

(ert-deftest tlaplus-backend-test-tlc-invocation ()
  (tlaplus-backend-test-with-programs dir '(("tlc" "exit 0"))
    (let* ((tlaplus-library-path (list (expand-file-name "mods" dir)))
           (tlaplus-tlc-arguments '("-workers" "1"))
           (process-environment '("HOME=/h"))
           (inv (tlaplus-checker-invocation
                 (tlaplus-checker-get 'tlc) "Spec.tla"
                 :config "MC.cfg" :arguments '("-deadlock") :metadir "/tmp/m"
                 :directory dir)))
      (should (equal (car inv) '("tlc" "-workers" "1" "-deadlock" "-metadir" "/tmp/m"
                                 "-config" "MC.cfg" "Spec.tla")))
      ;; Module directories travel as the JVM property.
      (should (equal (cdr inv)
                     (list (concat "JAVA_TOOL_OPTIONS=-DTLA-Library="
                                   (expand-file-name "mods" dir))
                           "HOME=/h"))))))

(ert-deftest tlaplus-backend-test-tla-rs-invocation ()
  (tlaplus-backend-test-with-programs dir '(("tla-rs" "exit 0"))
    (let* ((tlaplus-library-path (list (expand-file-name "mods" dir)))
           (tlaplus-tla-rs-arguments '("-workers" "auto"))
           (process-environment '("HOME=/h"))
           (inv (tlaplus-checker-invocation
                 (tlaplus-checker-get 'tla-rs) "Spec.tla"
                 :config "MC.cfg" :metadir "/tmp/m" :directory dir)))
      ;; No -metadir (tla-rs keeps states in memory), flags for modules.
      (should (equal (car inv) (list "tla-rs" "-workers" "auto" "-config" "MC.cfg"
                                     "-library" (expand-file-name "mods" dir)
                                     "Spec.tla")))
      (should (equal (cdr inv) '("HOME=/h"))))))

(ert-deftest tlaplus-backend-test-everystate-invocation ()
  (tlaplus-backend-test-with-programs dir '(("everystate" "exit 0"))
    (let* ((tlaplus-library-path (list (expand-file-name "a" dir) (expand-file-name "b" dir)))
           (tlaplus-everystate-arguments '("-workers" "auto"))
           (process-environment '("HOME=/h"))
           (inv (tlaplus-checker-invocation
                 (tlaplus-checker-get 'everystate) "Spec.tla"
                 :config "MC.cfg" :metadir "/tmp/m" :directory dir)))
      ;; The module path is TLC's property, as one argument.
      (should (equal (car inv)
                     (list "everystate" "-workers" "auto" "-config" "MC.cfg"
                           (concat "-DTLA-Library=" (expand-file-name "a" dir)
                                   path-separator (expand-file-name "b" dir))
                           "Spec.tla")))
      (should (equal (cdr inv) '("HOME=/h"))))))

(ert-deftest tlaplus-backend-test-translators ()
  (should (eq (tlaplus-translator-name (tlaplus-translator-get)) 'pcal))
  (should-error (tlaplus-translator-get 'nope) :type 'user-error)
  (should (safe-local-variable-p 'tlaplus-pcal-translator 'everystate))
  (should-not (safe-local-variable-p 'tlaplus-pcal-translator 'evil))
  (tlaplus-backend-test-with-programs dir '(("everystate" "exit 0") ("pcal" "exit 0"))
    (let ((tlaplus-pcal-arguments nil) (tlaplus-pcal-write-cfg nil))
      (should (equal (tlaplus-pcal-command "/x/A.tla")
                     '("pcal" "-nocfg" "A.tla")))
      (let ((tlaplus-pcal-translator 'everystate))
        (should (equal (tlaplus-pcal-command "/x/A.tla")
                       '("everystate" "pcal" "-nocfg" "A.tla")))))))

(ert-deftest tlaplus-backend-test-no-metadir-for-tla-rs ()
  (let ((tlaplus-tlc-metadir 'temp)
        (m (tlaplus-model-create :spec "/x/S.tla" :checker 'tla-rs)))
    (should (equal (tlaplus--metadir-for m) '(nil)))))

(ert-deftest tlaplus-backend-test-non-java-tools ()
  (tlaplus-test-with-temp-dir dir
    (let ((jar (expand-file-name "tla2tools.jar" dir))
          (nix (expand-file-name "nix" dir)))
      (write-region "" nil jar)
      (write-region "#!/bin/sh\n" nil nix)
      (set-file-modes nix #o755)
      (let ((exec-path (list dir))
            (tlaplus-tools-jar jar)
            (tlaplus-use-nix 'auto)
            (tlaplus-nix-tool-installables nil))
        ;; The jar does not provide tla-rs, and neither does nixpkgs#tlaplus18.
        (should-error (tlaplus-tool-command 'tla-rs) :type 'tlaplus-tool-missing)
        (let ((tlaplus-nix-tool-installables '((tla-rs . ".#tla-rs"))))
          (should (equal (tlaplus-tool-command 'tla-rs "S.tla")
                         '("nix" "--extra-experimental-features" "nix-command flakes"
                           "shell" ".#tla-rs" "--command" "tla-rs" "S.tla"))))))))

(ert-deftest tlaplus-backend-test-merge-arguments ()
  (should (equal (tlaplus-merge-arguments '("-workers" "auto" "-noGenerateSpecTE")
                                          '("-workers" "1"))
                 '("-noGenerateSpecTE" "-workers" "1")))
  (should (equal (tlaplus-merge-arguments '("-deadlock" "-workers" "auto")
                                          '("-deadlock"))
                 '("-workers" "auto" "-deadlock")))
  (should (equal (tlaplus-merge-arguments '("-workers" "auto") nil)
                 '("-workers" "auto"))))

(ert-deftest tlaplus-backend-test-merge-equals-options ()
  (should (equal (tlaplus-merge-arguments '("--length=10" "--max-run=100") '("--length=3"))
                 '("--max-run=100" "--length=3"))))

(ert-deftest tlaplus-backend-test-model-arguments-replace-defaults ()
  (tlaplus-backend-test-with-programs dir '(("tla-rs" "exit 0"))
    (let ((tlaplus-tla-rs-arguments '("-workers" "auto")))
      (should (equal (car (tlaplus-checker-invocation
                           (tlaplus-checker-get 'tla-rs) "S.tla"
                           :arguments '("-workers" "1") :directory dir))
                     '("tla-rs" "-workers" "1" "S.tla"))))))

(ert-deftest tlaplus-backend-test-tla-rs-parser-arguments ()
  ;; tla-rs picks the tool from its first argument.
  (tlaplus-backend-test-with-programs dir '(("tla-rs" "exit 0"))
    (let ((tlaplus-library-path (list (expand-file-name "mods" dir))))
      (should (equal (car (tlaplus-parser-invocation
                           (tlaplus-parser-get 'tla-rs) "M.tla" dir))
                     (list "tla-rs" "tla2sany.xml.XMLExporter"
                           "-I" (expand-file-name "mods" dir) "M.tla"))))))

;;;; A stand-in checker and parser exercise the whole pipeline

(defconst tlaplus-backend-test--fake-checker-script
  "printf '%s\\n' \"$@\" > \"$(dirname \"$0\")/args\"
cat \"$FAKE_OUTPUT\"
exit 12
"
  "A checker that records its arguments and replays TLC output.")

(defun tlaplus-backend-test--define-fake-checker ()
  "Register the `fake' checker used by these tests."
  (tlaplus-define-checker 'fake :tool 'fake
                          :library (tlaplus-library-flag "-lib")
                          :metadir nil))

(ert-deftest tlaplus-backend-test-fake-checker-end-to-end ()
  (tlaplus-backend-test-with-programs dir
      `(("fake-tlc" ,tlaplus-backend-test--fake-checker-script))
    (let ((tlaplus-checkers (copy-alist tlaplus-checkers))
          (tlaplus-tool-programs (cons '(fake "fake-tlc" nil) tlaplus-tool-programs))
          (tlaplus-library-path (list (expand-file-name "mods" dir)))
          (process-environment
           (cons (concat "FAKE_OUTPUT=" (tlaplus-test-fixture "output/invariant.txt"))
                 process-environment)))
      (tlaplus-backend-test--define-fake-checker)
      (let* ((model (tlaplus-model-create :spec (tlaplus-test-fixture "Small.tla")
                                          :config (tlaplus-test-fixture "Broken.cfg")))
             (sync (tlaplus-tlc-run-sync model 'fake)))
        (should (eq (tlaplus-result-status sync) 'fail))
        (should (equal (tlaplus-result-message sync) "Invariant Small is violated."))
        (should (equal (with-temp-buffer
                         (insert-file-contents (expand-file-name "args" dir))
                         (split-string (buffer-string) "\n" t))
                       (list "-config" "Broken.cfg"
                             "-lib" (expand-file-name "mods" dir) "Small.tla")))
        ;; Asynchronously, with the checker chosen per run.
        (let* ((done nil)
               (buf (tlaplus-tlc-run (list model) :checker 'fake :display nil
                                     :callback (lambda (rs) (setq done rs)))))
          (unwind-protect
              (progn
                (with-timeout (20 (error "Run did not finish"))
                  (while (not done) (accept-process-output nil 0.05)))
                (should (eq (tlaplus-result-status (car done)) 'fail))
                (with-current-buffer buf
                  (should (string-search "=== Broken (Broken.cfg) [fake]"
                                         (buffer-string))))
                (should (eq (plist-get (cdr tlaplus--last-run) :checker) 'fake)))
            (kill-buffer buf)))))))

(ert-deftest tlaplus-backend-test-unknown-checker-is-an-error-result ()
  (let* ((done nil)
         (buf (tlaplus-tlc-run (list (tlaplus-model-create
                                      :spec (tlaplus-test-fixture "Counter.tla")
                                      :checker 'no-such-checker))
                               :display nil :callback (lambda (rs) (setq done rs)))))
    (unwind-protect
        (progn
          (should done)
          (should (eq (tlaplus-result-status (car done)) 'error))
          (should (string-match-p "Unknown TLA\\+ checker"
                                  (tlaplus-result-message (car done)))))
      (kill-buffer buf))))

(ert-deftest tlaplus-backend-test-stderr-parser ()
  ;; A parser whose SANY-style report is on stderr, with noise on stdout.
  (tlaplus-backend-test-with-programs dir
      `(("fake-sany" ,(format "echo '<modules>line 1, col 1</modules>'\ncat %s >&2\n"
                              (shell-quote-argument
                               (tlaplus-test-fixture "sany/Sem.txt")))))
    (let ((tlaplus-parsers (copy-alist tlaplus-parsers))
          (tlaplus-tool-programs (cons '(fake-sany "fake-sany" nil) tlaplus-tool-programs)))
      (tlaplus-define-parser 'fake :tool 'fake-sany :stream 'stderr
                             :library (tlaplus-library-flag "-I"))
      (let ((tlaplus-parser 'fake)
            (reported :none))
        (with-temp-buffer
          (insert "---- MODULE Sem ----\nEXTENDS Naturals\nFoo == y + 1\n====\n")
          (tlaplus-mode)
          (tlaplus-flymake (lambda (d &rest _) (setq reported d)))
          (with-timeout (10 (error "No report"))
            (while (eq reported :none) (accept-process-output nil 0.05)))
          (should (= (length reported) 1))
          (should (equal (flymake-diagnostic-text (car reported))
                         "Unknown operator: `y'.")))))))

(provide 'tlaplus-backend-test)
;;; tlaplus-backend-test.el ends here
