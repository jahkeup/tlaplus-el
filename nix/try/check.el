;;; check.el --- Headless test of the `nix run .#try' session  -*- lexical-binding: t; -*-

;;; Commentary:

;; Run by checks.try as `tlaplus-emacs --batch -l check.el'.  Batch mode
;; skips the init file, so load the session's own first.

;;; Code:

(load (expand-file-name "init.el" user-emacs-directory) nil t)

(defun try-check (what ok)
  "Report WHAT, failing the run unless OK."
  (princ (format "%s %s\n" (if ok "ok  " "FAIL") what))
  (unless ok (kill-emacs 1)))

(let* ((state (getenv "TLAPLUS_TRY_DIR"))
       (demo (expand-file-name "demo/" state)))
  (try-check "state lives in the session directory"
             (string-prefix-p (file-name-as-directory state)
                              (expand-file-name user-emacs-directory)))
  (try-check "TMPDIR is the session's"
             (string-prefix-p (file-name-as-directory state)
                              (expand-file-name temporary-file-directory)))
  (try-check "better-defaults is enabled"
             (and (featurep 'better-defaults) (bound-and-true-p save-place-mode)
                  (bound-and-true-p savehist-mode) (bound-and-true-p show-paren-mode)))
  (try-check "better-defaults keeps its state in the session"
             (string-prefix-p (file-name-as-directory state)
                              (expand-file-name save-place-file)))
  (try-check "the manual is on Info's path (C-h i)"
             (progn (require 'info) (Info-find-file "tlaplus" t)))
  (try-check "M-x tlaplus-info opens it"
             (save-window-excursion
               (tlaplus-info)
               (prog1 (with-current-buffer "*info*" (equal Info-current-node "Top"))
                 (kill-buffer "*info*"))))
  (try-check "no backups, auto-saves or lock files"
             (not (or make-backup-files auto-save-default create-lockfiles)))
  ;; Edit and save a demo file: nothing may appear beside it.
  (let ((spec (expand-file-name "specs/Counter.tla" demo)))
    (with-current-buffer (find-file-noselect spec)
      (try-check "specs open in a TLA+ mode" (derived-mode-p 'tlaplus-mode))
      (try-check "tree-sitter grammar available" (eq major-mode 'tlaplus-ts-mode))
      (try-check "Flymake runs SANY and Apalache"
                 (and (memq #'tlaplus-flymake flymake-diagnostic-functions)
                      (memq #'tlaplus-apalache-flymake flymake-diagnostic-functions)))
      (goto-char (point-max))
      (insert "\\* edited\n")
      (do-auto-save t)
      (save-buffer)
      (kill-buffer)))
  (try-check "nothing written beside edited files"
             (equal (directory-files (expand-file-name "specs" demo) nil "\\`[^.]")
                    '("Counter.cfg" "Counter.tla" "Transfer.cfg" "Transfer.tla")))
  (with-current-buffer (find-file-noselect (expand-file-name "src/counter.go" demo))
    (try-check "implementation code is wired up" (bound-and-true-p tlaplus-dev-mode)))
  ;; Every model shipped with the tour passes, so the first suite run is green.
  (let* ((default-directory demo)
         (results (mapcar (lambda (m) (tlaplus-tlc-run-sync m))
                          (tlaplus-discover-models demo))))
    (try-check (format "the example models pass (%d)" (length results))
               (and results
                    (cl-every (lambda (r) (eq (tlaplus-result-status r) 'pass)) results))))
  ;; The tour: each block gives the outcome its text promises.
  (with-current-buffer (find-file-noselect (expand-file-name "README.org" demo))
    (try-check "the tour is indented under its headings" (bound-and-true-p org-indent-mode))
    (try-check "tour blocks run without confirmation prompts"
               (not (funcall org-confirm-babel-evaluate "tlaplus" "")))
    (pcase-dolist (`(,name ,expect)
                   '(("doctor" "\\`TLA\\+ doctor: OK")
                     ("counter" "\\`PASS Counter: 4 distinct states\\'")
                     ("knob" "\\`PASS Counter: 11 distinct states\\'")
                     ("bounded" "\\`PASS Counter#Bounded: 4 distinct states\\'")
                     ("symbolic" "\\`PASS Counter: no error up to length 5 (bounded)\\'")
                     ("inductive" "\\`PASS[^\n]*\nPASS[^\n]*\nPASS[^\n]*\\'")
                     ("typeset" "\\`\\\\begin{tlatex}")
                     ("violation" "\\`State 1: <Initial predicate>\n[^\0]*x = 2\\'")
                     ("fixed" "\\`PASS Counter#Small: 2 distinct states\\'")))
      (org-babel-goto-named-src-block name)
      (let ((result (org-babel-execute-src-block)))
        (try-check (format "tour step %s: %S" name result)
                   (and (stringp result) (string-match-p expect result)))))
    (org-babel-goto-named-src-block "table")
    (let ((table (org-babel-execute-src-block)))
      (try-check "tour step table" (equal (nth 2 table) '("Counter" "pass" 6 ""))))
    (set-buffer-modified-p nil))
  (let ((findings (tlaplus-doctor-run)))
    (princ (tlaplus-doctor-format findings))
    (try-check "the doctor finds no failures"
               (not (seq-find (lambda (f) (eq (tlaplus-doctor-finding-status f) 'fail))
                              findings)))))

(kill-emacs 0)

;;; check.el ends here
