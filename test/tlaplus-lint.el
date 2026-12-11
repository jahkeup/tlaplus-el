;;; tlaplus-lint.el --- Lint drivers for the Makefile  -*- lexical-binding: t; -*-

;;; Commentary:

;; Batch entry points for checkdoc and package-lint.  Each exits non-zero
;; when any diagnostics are reported so that `make lint' fails loudly.

;;; Code:

(require 'checkdoc)

(defun tlaplus-lint--files ()
  "Return the files named on the command line."
  (prog1 command-line-args-left
    (setq command-line-args-left nil)))

(defun tlaplus-lint-checkdoc ()
  "Run checkdoc on the files given on the command line."
  (let ((failed nil)
        (checkdoc-diagnostic-buffer "*checkdoc*"))
    (dolist (file (tlaplus-lint--files))
      (with-current-buffer (find-file-noselect file)
        (let ((checkdoc-autofix-flag 'never)
              (checkdoc-create-error-function
               (lambda (text start _end &optional _unfixable)
                 (setq failed t)
                 (message "%s:%d: %s" file (line-number-at-pos start) text)
                 nil)))
          (checkdoc-current-buffer t))))
    (kill-emacs (if failed 1 0))))

(defun tlaplus-lint-package ()
  "Run package-lint on the files given on the command line."
  (unless (require 'package-lint nil t)
    (message "package-lint is not installed; run via scripts/nix-run")
    (kill-emacs 2))
  (let ((package-lint-main-file "tlaplus.el")
        (failed nil))
    (dolist (file (tlaplus-lint--files))
      (with-current-buffer (find-file-noselect file)
        (dolist (issue (package-lint-buffer))
          (pcase-let ((`(,line ,col ,type ,msg) issue))
            (when (eq type 'error) (setq failed t))
            (message "%s:%d:%d: %s: %s" file line col type msg)))))
    (kill-emacs (if failed 1 0))))

(provide 'tlaplus-lint)
;;; tlaplus-lint.el ends here
