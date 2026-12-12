;;; tlaplus-apalache-test.el --- Tests for tlaplus-apalache  -*- lexical-binding: t; -*-

;;; Commentary:

;; Units run on output recorded from Apalache 0.63.0; the rest needs
;; apalache-mc and is skipped without it, unless TLAPLUS_CONFORMANCE_REQUIRE
;; names apalache.

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-apalache)
(require 'ob-tlaplus)

(defconst tlaplus-apalache-test-dir (tlaplus-test-fixture "apalache")
  "Apalache fixtures.")

(defun tlaplus-apalache-test--fixture (name)
  "Return the path of Apalache fixture NAME."
  (expand-file-name name tlaplus-apalache-test-dir))

(defun tlaplus-apalache-test--output (name)
  "Return the recorded Apalache output NAME."
  (with-temp-buffer
    (insert-file-contents (tlaplus-apalache-test--fixture (format "output/%s.txt" name)))
    (buffer-string)))

(defun tlaplus-apalache-test--available-p ()
  "Return non-nil if apalache-mc can run; fail if it is required."
  (let ((tlaplus-use-nix nil))
    (or (tlaplus-tool-available-p 'apalache)
        (and (member "apalache" (split-string (or (getenv "TLAPLUS_CONFORMANCE_REQUIRE") "")))
             (ert-fail "apalache-mc is required but not installed")))))

(defmacro tlaplus-apalache-test-with-programs (dir &rest body)
  "Run BODY with a stand-in apalache-mc on `exec-path' in DIR."
  (declare (indent 1) (debug t))
  `(tlaplus-test-with-temp-dir ,dir
     (let ((file (expand-file-name "apalache-mc" ,dir)))
       (write-region "#!/bin/sh\nexit 0\n" nil file)
       (set-file-modes file #o755))
     (let ((exec-path (cons ,dir exec-path)) (tlaplus-use-nix nil))
       ,@body)))

;;;; Units

(ert-deftest tlaplus-apalache-test-invocation ()
  (tlaplus-apalache-test-with-programs dir
    (let ((tlaplus-apalache-length 10)
          (tlaplus-apalache-arguments nil)
          (tlaplus-library-path nil))
      (should (equal (car (tlaplus-checker-invocation
                           (tlaplus-checker-get 'apalache) "Spec.tla"
                           :config "MC.cfg" :metadir "/tmp/run" :directory dir))
                     '("apalache-mc" "check" "--length=10" "--config=MC.cfg"
                       "--out-dir=/tmp/run/out" "Spec.tla")))
      ;; A model's --length replaces the default bound.
      (should (equal (car (tlaplus-checker-invocation
                           (tlaplus-checker-get 'apalache) "Spec.tla"
                           :arguments '("--length=3") :metadir "/tmp/run" :directory dir))
                     '("apalache-mc" "check" "--length=3" "--out-dir=/tmp/run/out" "Spec.tla")))
      (should (equal (car (tlaplus-checker-invocation
                           (tlaplus-checker-get 'apalache-simulate) "Spec.tla"
                           :metadir "/tmp/run" :directory dir))
                     '("apalache-mc" "simulate" "--length=10" "--max-run=100"
                       "--out-dir=/tmp/run/out" "Spec.tla"))))))

(ert-deftest tlaplus-apalache-test-always-has-a-run-directory ()
  ;; Without one Apalache writes _apalache-out beside the spec.
  (let ((tlaplus-tlc-metadir nil)
        (m (tlaplus-model-create :spec (tlaplus-apalache-test--fixture "Counter.tla")
                                 :checker 'apalache)))
    (pcase-let ((`(,dir . ,temp) (tlaplus--metadir-for m)))
      (unwind-protect
          (progn (should temp) (should (file-directory-p dir)))
        (delete-directory dir t)))))

(ert-deftest tlaplus-apalache-test-staging ()
  (tlaplus-test-with-temp-dir stage
    (let ((staged (tlaplus-apalache--stage
                   (tlaplus-apalache-test--fixture "UsesLib.tla")
                   (list (tlaplus-apalache-test--fixture "lib"))
                   (expand-file-name "modules" stage))))
      (should (equal (file-name-nondirectory staged) "UsesLib.tla"))
      (should (file-symlink-p (expand-file-name "modules/LibMod.tla" stage)))
      (should (file-symlink-p (expand-file-name "modules/Counter.tla" stage))))))

(ert-deftest tlaplus-apalache-test-classify ()
  (pcase-dolist (`(,name ,code ,status ,message)
                 '(("pass" 0 pass "no error up to length 10 (bounded)")
                   ("invariant" 12 fail "Invariant Small is violated in state 2.")
                   ("deadlock" 12 fail "Deadlock reached.")
                   ;; NotInductive is a conjunction: two conditions, one name.
                   ("split" 12 fail "Invariant NotInductive is violated in state 1.")))
    (let ((c (tlaplus-apalache-classify (tlaplus-apalache-test--output name) code)))
      (should (eq (plist-get c :status) status))
      (should (equal (plist-get c :message) message))))
  (let ((c (tlaplus-apalache-classify (tlaplus-apalache-test--output "typecheck") 120)))
    (should (eq (plist-get c :status) 'error))
    (should (string-prefix-p "[TypeError.tla:7:14-7:21]: An operator" (plist-get c :message)))))

(ert-deftest tlaplus-apalache-test-report ()
  (tlaplus-test-with-temp-dir dir
    (let ((cex (expand-file-name "violation0.tla" dir)))
      (write-region "---- MODULE counterexample ----\n====\n" nil cex)
      (should (string-prefix-p
               "Counterexample (violation0.tla):\n---- MODULE counterexample"
               (tlaplus-apalache-report
                (format "Check the trace in: %s, %s/x.itf.json I@1:2:3\n" cex dir) dir)))
      (should-not (tlaplus-apalache-report "EXITCODE: OK\n" dir)))))

(ert-deftest tlaplus-apalache-test-parse-typecheck ()
  (with-temp-buffer
    (insert-file-contents (tlaplus-apalache-test--fixture "TypeError.tla"))
    (tlaplus-mode)
    (should (equal (mapcar (lambda (d) (list (plist-get d :line) (plist-get d :col)
                                             (plist-get d :end-col)))
                           (tlaplus-apalache-parse-typecheck
                            (tlaplus-apalache-test--output "typecheck") "TypeError"
                            (current-buffer)))
                   '((7 14 21) (7 1 21)))))
  ;; Missing annotations come without a location: placed on the name.
  (with-temp-buffer
    (insert-file-contents (tlaplus-apalache-test--fixture "Partial.tla"))
    (tlaplus-mode)
    (let* ((d (car (tlaplus-apalache-parse-typecheck
                    (tlaplus-apalache-test--output "missing") "Partial" (current-buffer))))
           (diag (car (tlaplus-apalache--diagnostics (current-buffer) (list d)))))
      (should (equal (buffer-substring (flymake-diagnostic-beg diag) (flymake-diagnostic-end diag))
                     "y"))
      (should (equal (flymake-diagnostic-text diag)
                     "Apalache: Expected a type annotation for VARIABLE y")))))

(ert-deftest tlaplus-apalache-test-unannotated-buffers-are-skipped ()
  (with-temp-buffer
    (insert "---- MODULE U ----\nVARIABLE x\n====\n")
    (tlaplus-mode)
    (let ((reported :none) (tlaplus-use-nix nil) (exec-path nil))
      ;; Not even the tool is needed.
      (tlaplus-apalache-flymake (lambda (d &rest _) (setq reported d)))
      (should (null reported)))))

(ert-deftest tlaplus-apalache-test-inductive-models ()
  (let* ((m (tlaplus-model-create :name "Counter"
                                  :spec (tlaplus-apalache-test--fixture "Counter.tla")
                                  :config (tlaplus-apalache-test--fixture "Counter.cfg")))
         (models (tlaplus-inductive-models m "IndInv" "Safe")))
    (should (equal (mapcar #'tlaplus-model-name models)
                   '("Counter: Init => IndInv" "Counter: IndInv /\\ Next => IndInv'"
                     "Counter: IndInv => Safe")))
    (should (equal (tlaplus-model-arguments (nth 1 models))
                   '("--init=IndInv" "--inv=IndInv" "--length=1")))
    (should (cl-every (lambda (x) (eq (tlaplus-model-checker x) 'apalache)) models))
    ;; --init only works with INIT/NEXT, so SPECIFICATION is replaced.
    (let ((sections (tlaplus-cfg-sections (tlaplus-model-config (car models)))))
      (should (equal (tlaplus-cfg-names sections 'init) '("Init")))
      (should (equal (tlaplus-cfg-names sections 'next) '("Next")))
      (should-not (assq 'specification sections))
      (should-not (assq 'invariants sections)))
    (should (= (length (tlaplus-inductive-models m "IndInv")) 2))))

;;;; With Apalache

(defun tlaplus-apalache-test--check (spec cfg &rest args)
  "Check SPEC with CFG and ARGS using Apalache; return the result."
  (let ((tlaplus-use-nix nil))
    (tlaplus-tlc-run-sync
     (tlaplus-model-create :spec (tlaplus-apalache-test--fixture spec)
                           :config (tlaplus-apalache-test--fixture cfg)
                           :arguments args)
     'apalache)))

(ert-deftest tlaplus-apalache-test-real-check ()
  (skip-unless (tlaplus-apalache-test--available-p))
  (let ((before (directory-files tlaplus-apalache-test-dir)))
    (let ((r (tlaplus-apalache-test--check "Counter.tla" "Counter.cfg" "--length=4")))
      (should (eq (tlaplus-result-status r) 'pass))
      (should (equal (tlaplus-result-message r) "no error up to length 4 (bounded)")))
    (let ((r (tlaplus-apalache-test--check "Counter.tla" "Broken.cfg")))
      (should (eq (tlaplus-result-status r) 'fail))
      (should (equal (tlaplus-result-message r) "Invariant Small is violated in state 2."))
      ;; The counterexample is read before the run directory goes.
      (should (with-current-buffer " *tlaplus-output*"
                (string-search "MODULE counterexample" (buffer-string)))))
    (should (equal (tlaplus-result-message
                    (tlaplus-apalache-test--check "Counter.tla" "Deadlock.cfg"))
                   "Deadlock reached."))
    ;; Library modules are staged next to the spec.
    (let ((tlaplus-library-path (list (tlaplus-apalache-test--fixture "lib"))))
      (should (eq (tlaplus-result-status
                   (tlaplus-apalache-test--check "UsesLib.tla" "UsesLib.cfg"))
                  'pass)))
    ;; No _apalache-out or anything else beside the specs.
    (should (equal (directory-files tlaplus-apalache-test-dir) before))))

(ert-deftest tlaplus-apalache-test-real-inductive ()
  (skip-unless (tlaplus-apalache-test--available-p))
  (let* ((tlaplus-use-nix nil)
         (m (tlaplus-model-create :name "Counter"
                                  :spec (tlaplus-apalache-test--fixture "Counter.tla")
                                  :config (tlaplus-apalache-test--fixture "Counter.cfg")))
         (run (lambda (inv safety)
                (let ((done nil))
                  (let ((buf (tlaplus-tlc-run (tlaplus-inductive-models m inv safety)
                                              :display nil
                                              :callback (lambda (rs) (setq done rs)))))
                    (with-timeout (300 (error "Timed out"))
                      (while (not done) (accept-process-output nil 0.1)))
                    (prog1 (cons (mapcar #'tlaplus-result-status done)
                                 (with-current-buffer buf (buffer-string)))
                      (kill-buffer buf)))))))
    (should (equal (car (funcall run "IndInv" "Safe")) '(pass pass pass)))
    (let ((not-inductive (funcall run "NotInductive" nil)))
      (should (equal (car not-inductive) '(pass fail)))
      (should (string-search "MODULE counterexample" (cdr not-inductive))))))

(ert-deftest tlaplus-apalache-test-real-flymake ()
  (skip-unless (tlaplus-apalache-test--available-p))
  (let ((tlaplus-use-nix nil))
    (pcase-dolist (`(,file ,expected)
                   '(("TypeError.tla" (7 "x + TRUE"))
                     ("Partial.tla" (6 "y"))
                     ("Counter.tla" nil)))
      (let ((buf (find-file-noselect (tlaplus-apalache-test--fixture file)))
            (reported :none))
        (unwind-protect
            (with-current-buffer buf
              (tlaplus-apalache-flymake (lambda (d &rest _) (setq reported d)))
              (with-timeout (120 (error "No report for %s" file))
                (while (eq reported :none) (accept-process-output nil 0.1)))
              (should (equal (and reported
                                  (let ((d (car reported)))
                                    (list (line-number-at-pos (flymake-diagnostic-beg d))
                                          (buffer-substring (flymake-diagnostic-beg d)
                                                            (flymake-diagnostic-end d)))))
                             expected)))
          (kill-buffer buf))))))

(ert-deftest tlaplus-apalache-test-real-typecheck-command ()
  (skip-unless (tlaplus-apalache-test--available-p))
  (let ((tlaplus-use-nix nil)
        (buf (find-file-noselect (tlaplus-apalache-test--fixture "TypeError.tla"))))
    (unwind-protect
        (with-current-buffer buf
          (let ((comp (tlaplus-apalache-typecheck)))
            (with-current-buffer comp
              (with-timeout (120 (error "Typecheck did not finish"))
                (while (get-buffer-process comp) (accept-process-output nil 0.1)))
              (compilation--ensure-parse (point-max))
              (goto-char (point-min))
              (search-forward "[TypeError.tla:7:14-7:21]")
              (let* ((msg (get-text-property (match-beginning 0) 'compilation-message))
                     (loc (compilation--message->loc msg)))
                (should (= (compilation--loc->line loc) 7))))
            (kill-buffer comp)))
      (kill-buffer buf))))

(ert-deftest tlaplus-apalache-test-real-babel ()
  (skip-unless (tlaplus-apalache-test--available-p))
  (tlaplus-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.org" dir))
          (org-confirm-babel-evaluate nil)
          (tlaplus-use-nix nil))
      (write-region
       (concat "#+name: model\n#+begin_src tlaplus-cfg\nCONSTANT Max = 3\nSPECIFICATION Spec\nINVARIANT TypeOK\nCHECK_DEADLOCK FALSE\n#+end_src\n\n"
               "#+begin_src tlaplus :cfg model :checker apalache :length 2\n"
               (with-temp-buffer (insert-file-contents (tlaplus-apalache-test--fixture "Counter.tla"))
                                 (buffer-string))
               "#+end_src\n\n"
               "#+begin_src tlaplus :cfg model :action inductive :invariant IndInv :safety Safe\n"
               (with-temp-buffer (insert-file-contents (tlaplus-apalache-test--fixture "Counter.tla"))
                                 (buffer-string))
               "#+end_src\n")
       nil file)
      (let ((buf (find-file-noselect file)))
        (unwind-protect
            (with-current-buffer buf
              (goto-char (point-min))
              (search-forward ":checker apalache")
              (should (equal (org-babel-execute-src-block)
                             "PASS Counter: no error up to length 2 (bounded)"))
              (search-forward ":action inductive")
              (should (equal (org-babel-execute-src-block)
                             (string-join
                              '("PASS Counter: Init => IndInv: no error up to length 0 (bounded)"
                                "PASS Counter: IndInv /\\ Next => IndInv': no error up to length 1 (bounded)"
                                "PASS Counter: IndInv => Safe: no error up to length 0 (bounded)")
                              "\n"))))
          (with-current-buffer buf (set-buffer-modified-p nil))
          (kill-buffer buf))))))

(provide 'tlaplus-apalache-test)
;;; tlaplus-apalache-test.el ends here
