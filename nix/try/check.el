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
                    '("Broken.cfg" "Counter.cfg" "Counter.tla" "Transfer.cfg"
                      "Transfer.tla")))
  (with-current-buffer (find-file-noselect (expand-file-name "src/counter.go" demo))
    (try-check "implementation code is wired up" (bound-and-true-p tlaplus-dev-mode)))
  (let ((findings (tlaplus-doctor-run)))
    (princ (tlaplus-doctor-format findings))
    (try-check "the doctor finds no failures"
               (not (seq-find (lambda (f) (eq (tlaplus-doctor-finding-status f) 'fail))
                              findings)))))

(kill-emacs 0)

;;; check.el ends here
