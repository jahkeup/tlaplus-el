;;; melpa-smoke.el --- Install a built package archive and exercise it  -*- lexical-binding: t; -*-

;;; Commentary:

;; Used by scripts/melpa-rehearsal: installs TLAPLUS_ARCHIVE with
;; `package-install-file' into a private `package-user-dir', then checks,
;; in a second Emacs that only activates packages, what a user gets out
;; of the box.  Exits non-zero on any failure.

;;; Code:

(require 'package)
(require 'seq)

(defvar tlaplus-smoke--failed nil)

(defun tlaplus-smoke--check (what ok &optional detail)
  "Report WHAT as passed when OK, else as failed with DETAIL."
  (message "%s %s%s" (if ok "ok  " "FAIL") what
           (if (and detail (not ok)) (format ": %s" detail) ""))
  (unless ok (setq tlaplus-smoke--failed t)))

(setq package-user-dir (expand-file-name "elpa" user-emacs-directory)
      package-archives nil)

(defun tlaplus-smoke-install ()
  "Install the archive and check that it compiles cleanly."
  (package-initialize)
  (package-install-file (getenv "TLAPLUS_ARCHIVE"))
  (let ((log (get-buffer "*Compile-Log*")))
    (tlaplus-smoke--check
     "installs without compiler warnings"
     (or (null log)
         (with-current-buffer log
           (not (string-match-p "Warning\\|Error" (buffer-string)))))
     (and log (with-current-buffer log (buffer-string))))))

(defun tlaplus-smoke-use ()
  "Check the installed package as a user's next session would see it."
  (package-initialize)
  (tlaplus-smoke--check
   "only the autoloads are loaded at startup"
   (equal (seq-filter (lambda (f) (string-prefix-p "tlaplus" (symbol-name f)))
                      features)
          '(tlaplus-autoloads)))
  (let ((dir (make-temp-file "tlaplus-smoke" t)))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "A.tla" dir)
            (insert "---- MODULE A ----\nVARIABLE x\nInit == x = 0\n====\n"))
          (with-temp-file (expand-file-name "A.cfg" dir)
            (insert "INIT Init\n"))
          (dolist (f '(("A.tla" . tlaplus-mode) ("A.cfg" . tlaplus-cfg-mode)))
            (let ((buf (find-file-noselect (expand-file-name (car f) dir))))
              (tlaplus-smoke--check (format "%s opens in %s" (car f) (cdr f))
                                    (eq (buffer-local-value 'major-mode buf) (cdr f))
                                    (buffer-local-value 'major-mode buf))
              (kill-buffer buf))))
      (delete-directory dir t)))
  (tlaplus-smoke--check "Nix is not used unless enabled" (null tlaplus-use-nix))
  (tlaplus-smoke--check "AUCTeX is left alone"
                        (not (and (boundp 'LaTeX-mode-hook)
                                  (memq 'tlaplus-auctex-setup LaTeX-mode-hook))))
  (tlaplus-smoke--check "Org, ERT and AUCTeX are not loaded"
                        (not (or (featurep 'org) (featurep 'ert) (featurep 'tex))))
  (dolist (cmd '(tlaplus-test-dwim tlaplus-run-suite tlaplus-doctor tlaplus-info
                 tlaplus-dev-mode tlaplus-sany-check tlaplus-pcal-translate))
    (tlaplus-smoke--check (format "%s is an autoloaded command" cmd) (commandp cmd)))
  (tlaplus-info)
  (tlaplus-smoke--check "the manual opens"
                        (with-current-buffer "*info*"
                          (and Info-current-file
                               (string-match-p "tlaplus\\'" Info-current-file)))))

(if (getenv "TLAPLUS_SMOKE_USE")
    (tlaplus-smoke-use)
  (tlaplus-smoke-install)
  ;; A fresh process, as after restarting Emacs.
  (let* ((process-environment (cons "TLAPLUS_SMOKE_USE=1" process-environment))
         (code (call-process (expand-file-name invocation-name invocation-directory)
                             nil t nil "-Q" "--batch"
                             "-l" (or load-file-name buffer-file-name))))
    (message "%s" (string-trim (buffer-string)))
    (unless (eql code 0) (setq tlaplus-smoke--failed t))))

(kill-emacs (if tlaplus-smoke--failed 1 0))

;;; melpa-smoke.el ends here
