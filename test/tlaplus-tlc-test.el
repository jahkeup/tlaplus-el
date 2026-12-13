;;; tlaplus-tlc-test.el --- Tests for tlaplus-tlc  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-tlc)

(defun tlaplus-tlc-test--output (name)
  "Return the recorded TLC output fixture NAME."
  (with-temp-buffer
    (insert-file-contents (tlaplus-test-fixture (format "output/%s.txt" name)))
    (buffer-string)))

;;;; Classification of recorded TLC 1.8 output

(ert-deftest tlaplus-tlc-test-classify-pass ()
  (let ((c (tlaplus-tlc-classify (tlaplus-tlc-test--output "pass") 0)))
    (should (eq (plist-get c :status) 'pass))
    (should-not (plist-get c :message))
    (should (eql (plist-get c :distinct) 4))))

(ert-deftest tlaplus-tlc-test-classify-violations ()
  (pcase-dolist (`(,name ,code ,re)
                 '(("invariant" 12 "\\`Invariant Small is violated\\.\\'")
                   ("deadlock" 11 "\\`Deadlock reached\\.\\'")
                   ("assert" 14 "Assert evaluated to FALSE.*\"x too big\"")))
    (let ((c (tlaplus-tlc-classify (tlaplus-tlc-test--output name) code)))
      (should (eq (plist-get c :status) 'fail))
      (should (string-match-p re (plist-get c :message))))))

(ert-deftest tlaplus-tlc-test-classify-errors ()
  (let ((c (tlaplus-tlc-classify (tlaplus-tlc-test--output "config") 151)))
    (should (eq (plist-get c :status) 'error))
    (should (equal (plist-get c :message)
                   "The invariant Nope specified in the configuration file is not defined in the specification.")))
  (let ((c (tlaplus-tlc-classify (tlaplus-tlc-test--output "parse") 150)))
    (should (eq (plist-get c :status) 'error))
    (should (string-match-p "semantic analysis failed\\. Encountered" (plist-get c :message)))))

(ert-deftest tlaplus-tlc-test-classify-old-tlc-exit-zero ()
  ;; Some TLC releases exit 0 even when an invariant is violated.
  (let ((c (tlaplus-tlc-classify (tlaplus-tlc-test--output "invariant") 0)))
    (should (eq (plist-get c :status) 'fail))))

(ert-deftest tlaplus-tlc-test-classify-command ()
  (should (eq (plist-get (tlaplus-tlc-classify "Error: whatever" 0 t) :status) 'pass))
  (let ((c (tlaplus-tlc-classify "boom" 3 t)))
    (should (eq (plist-get c :status) 'fail))
    (should (equal (plist-get c :message) "exited with status 3"))))

;;;; Command lines

(ert-deftest tlaplus-tlc-test-command-line ()
  (let* ((tlaplus-tools-jar nil)
         (tlaplus-use-nix nil)
         (tlaplus-tlc-arguments '("-workers" "1"))
         (spec (tlaplus-test-fixture "Counter.tla"))
         (model (tlaplus-model-create :spec spec
                                      :config (tlaplus-test-fixture "Broken.cfg")
                                      :arguments '("-deadlock"))))
    (cl-letf (((symbol-function 'executable-find) (lambda (p &rest _) p)))
      (should (equal (tlaplus-model-command-line model "/tmp/meta")
                     '("tlc" "-workers" "1" "-deadlock" "-metadir" "/tmp/meta"
                       "-config" "Broken.cfg" "Counter.tla"))))
    (should (equal (tlaplus-model-default-directory model)
                   (file-name-as-directory tlaplus-test-fixtures)))
    (should (equal (tlaplus-model-display-name model) "Broken"))))

(ert-deftest tlaplus-tlc-test-paths-outside-the-run-directory ()
  ;; Relative paths that climb out of the directory break across symlinks.
  (should (equal (tlaplus--path-from "/specs/a/MC.cfg" "/specs/a/") "MC.cfg"))
  (should (equal (tlaplus--path-from "/specs/a/sub/MC.cfg" "/specs/a") "sub/MC.cfg"))
  (should (equal (tlaplus--path-from "/tmp/x/MC.cfg" "/specs/a/") "/tmp/x/MC.cfg")))

(ert-deftest tlaplus-tlc-test-command-model ()
  (let ((m (tlaplus-model-create :name "impl" :command "make trace"
                                 :directory "/tmp/")))
    (should (equal (tlaplus-model-command-line m)
                   (list shell-file-name shell-command-switch "make trace")))
    (should (equal (tlaplus-model-default-directory m) "/tmp/"))))

;;;; Compilation integration

(defun tlaplus-tlc-test--file-spec (loc)
  "Return the file name recorded for compilation location LOC."
  (car (compilation--file-struct->file-spec (compilation--loc->file-struct loc))))

(ert-deftest tlaplus-tlc-test-error-locations ()
  (with-temp-buffer
    (setq default-directory tlaplus-test-fixtures)
    (insert (tlaplus-tlc-test--output "invariant")
            "\n" (tlaplus-tlc-test--output "parse"))
    (tlaplus-tlc-mode)
    (compilation--ensure-parse (point-max))
    (goto-char (point-min))
    (search-forward "State 2: <Next line 6")
    (let ((msg (get-text-property (match-beginning 0) 'compilation-message)))
      (should msg)
      ;; Trace states are warnings, so `next-error' visits them.
      (should (= (compilation--message->type msg) 1))
      (let ((loc (compilation--message->loc msg)))
        (should (= (compilation--loc->line loc) 6))
        (should (equal (tlaplus-tlc-test--file-spec loc) "Counter"))))
    (search-forward "Encountered")
    (let ((msg (get-text-property (match-beginning 0) 'compilation-message)))
      (should msg)
      (should (= (compilation--message->type msg) 2))
      (should (string-suffix-p
               "Bad.tla" (tlaplus-tlc-test--file-spec
                          (compilation--message->loc msg)))))))

(ert-deftest tlaplus-tlc-test-results-summary ()
  (let ((rs (list (tlaplus-result-create :status 'pass)
                  (tlaplus-result-create :status 'fail)
                  (tlaplus-result-create :status 'error))))
    (should (equal (tlaplus-results-summary rs) "1 passed, 2 failed (3 models)"))))

(ert-deftest tlaplus-tlc-test-next-error-uses-model-directory ()
  ;; The run buffer's own directory is unrelated to the model's.
  (let ((buf (get-buffer-create "*tlaplus-test-next-error*")))
    (unwind-protect
        (with-current-buffer buf
          (setq default-directory temporary-file-directory)
          (insert (format "tlaplus: Entering directory '%s/'\n" tlaplus-test-fixtures)
                  (tlaplus-tlc-test--output "invariant"))
          (tlaplus-tlc-mode)
          (setq next-error-last-buffer buf)
          (goto-char (point-min))
          (save-window-excursion (next-error 1 t))
          (let ((spec (find-buffer-visiting (tlaplus-test-fixture "Counter.tla"))))
            (should spec)
            (should (= (with-current-buffer spec (line-number-at-pos)) 6))))
      (kill-buffer buf)
      (when-let* ((b (find-buffer-visiting (tlaplus-test-fixture "Counter.tla"))))
        (kill-buffer b)))))

;;;; Running (asynchronously, with a stand-in for TLC)

(ert-deftest tlaplus-tlc-test-async-run-with-commands ()
  (let* ((done nil)
         (hook-results nil)
         (tlaplus-run-finished-functions
          (list (lambda (rs) (setq hook-results rs))))
         (models (list (tlaplus-model-create :name "ok" :command "echo fine"
                                             :directory temporary-file-directory)
                       (tlaplus-model-create :name "bad" :command "echo nope; exit 4"
                                             :directory temporary-file-directory)))
         (buf (tlaplus-tlc-run models :title "Unit" :display nil
                               :callback (lambda (rs) (setq done rs)))))
    (unwind-protect
        (progn
          (with-timeout (20 (error "Run did not finish"))
            (while (not done) (accept-process-output nil 0.05)))
          (should (equal (mapcar #'tlaplus-result-status done) '(pass fail)))
          (should (eq hook-results done))
          (with-current-buffer buf
            (should (derived-mode-p 'tlaplus-tlc-mode))
            (should (string-match-p "=== Unit: 1 passed, 1 failed (2 models)"
                                    (buffer-string)))
            (should (string-match-p "^fine$" (buffer-string)))))
      (kill-buffer buf))))

(ert-deftest tlaplus-tlc-test-killing-buffer-removes-metadir ()
  (let* ((meta nil)
         (tlaplus-tlc-metadir 'temp)
         (model (tlaplus-model-create
                 :spec (expand-file-name "Spec.tla" temporary-file-directory))))
    ;; Stand in for TLC with a long-running process.
    (cl-letf (((symbol-function 'tlaplus-model-invocation)
               (lambda (_m dir &rest _)
                 (setq meta dir)
                 (cons '("sleep" "30") process-environment))))
      (let* ((buf (tlaplus-tlc-run (list model) :display nil))
             (proc (get-buffer-process buf)))
        (should (file-directory-p meta))
        (kill-buffer buf)
        (with-timeout (10 (error "Process did not exit"))
          (while (process-live-p proc) (accept-process-output nil 0.05)))
        (accept-process-output nil 0.1)
        (should-not (file-exists-p meta))))))

(ert-deftest tlaplus-tlc-test-missing-tools-is-an-error-result ()
  (let* ((tlaplus-tools-jar nil) (tlaplus-use-nix nil) (exec-path nil)
         (done nil)
         (buf (tlaplus-tlc-run (list (tlaplus-model-create
                                      :spec (tlaplus-test-fixture "Counter.tla")))
                               :display nil
                               :callback (lambda (rs) (setq done rs)))))
    (unwind-protect
        (progn
          (should done)
          (should (eq (tlaplus-result-status (car done)) 'error)))
      (kill-buffer buf))))

;;;; Settings of the buffer a run starts from

(defmacro tlaplus-tlc-test-with-local-tools (dir &rest body)
  "Run BODY in a buffer whose own `exec-path' has a fake tlc in DIR.
Like envrc or buffer-env, the buffer also has a local
`process-environment', and like .dir-locals.el a local
`tlaplus-tlc-arguments'.  The fake tlc prints its arguments and
TLAPLUS_TEST_ENV."
  (declare (indent 1) (debug t))
  `(tlaplus-test-with-temp-dir ,dir
     (let ((tlc (expand-file-name "tlc" ,dir)))
       (write-region "#!/bin/sh\necho \"args: $* env: $TLAPLUS_TEST_ENV\"\n"
                     nil tlc nil 'silent)
       (set-file-modes tlc #o755))
     (let ((tlaplus-tools-jar nil) (tlaplus-use-nix nil))
       (with-temp-buffer
         (setq default-directory ,dir)
         (setq-local exec-path (cons ,dir exec-path))
         (setq-local process-environment
                     (cons "TLAPLUS_TEST_ENV=local" process-environment))
         (setq-local tlaplus-tlc-arguments '("-workers" "7"))
         ,@body))))

(ert-deftest tlaplus-tlc-test-async-run-inherits-buffer-settings ()
  (tlaplus-tlc-test-with-local-tools dir
    (let* ((done nil)
           (model (tlaplus-model-create :spec (expand-file-name "A.tla" dir)))
           (wait (lambda (buf)
                   (with-timeout (10 (error "Run did not finish"))
                     (while (not done) (accept-process-output nil 0.05)))
                   (with-current-buffer buf (buffer-string))))
           (buf (tlaplus-tlc-run (list model) :display nil
                                 :callback (lambda (rs) (setq done rs)))))
      (unwind-protect
          (progn
            (should (string-match-p "args: -workers 7 .*A\\.tla env: local"
                                    (funcall wait buf)))
            (should (eq (tlaplus-result-status (car done)) 'pass))
            ;; A rerun from elsewhere keeps the settings of the first.
            (setq done nil)
            (with-temp-buffer
              (setq tlaplus--last-run
                    (list (list model) :callback (lambda (rs) (setq done rs))
                          :display nil))
              (tlaplus-tlc-rerun))
            (should (string-match-p "args: -workers 7 .* env: local"
                                    (funcall wait buf))))
        (kill-buffer buf)))))

(ert-deftest tlaplus-tlc-test-sync-run-inherits-buffer-settings ()
  (tlaplus-tlc-test-with-local-tools dir
    (let ((r (tlaplus-tlc-run-sync
              (tlaplus-model-create :spec (expand-file-name "A.tla" dir)))))
      (should (eq (tlaplus-result-status r) 'pass))
      (should (string-match-p "args: -workers 7 .* env: local"
                              (with-current-buffer " *tlaplus-output*"
                                (buffer-string)))))))

;;;; Running the real tools

(ert-deftest tlaplus-tlc-test-real-tlc ()
  (skip-unless (tlaplus-test-tools-available-p))
  (let ((tlaplus-tlc-arguments '("-workers" "1" "-noGenerateSpecTE")))
    (let ((r (tlaplus-tlc-run-sync
              (tlaplus-model-create :spec (tlaplus-test-fixture "Counter.tla")))))
      (should (eq (tlaplus-result-status r) 'pass))
      (should (eql (tlaplus-result-distinct r) 4)))
    (let ((r (tlaplus-tlc-run-sync
              (tlaplus-model-create :spec (tlaplus-test-fixture "Small.tla")
                                    :config (tlaplus-test-fixture "Broken.cfg")))))
      (should (eq (tlaplus-result-status r) 'fail))
      (should (eql (tlaplus-result-exit-code r) 12))
      (should (equal (tlaplus-result-message r) "Invariant Small is violated.")))
    ;; Nothing is left behind next to the specs.
    (should-not (file-exists-p (tlaplus-test-fixture "states")))))

(provide 'tlaplus-tlc-test)
;;; tlaplus-tlc-test.el ends here
