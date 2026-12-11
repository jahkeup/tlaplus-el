;;; tlaplus-test-helper.el --- Shared ERT helpers  -*- lexical-binding: t; -*-

;;; Commentary:

;; Loaded before every test file by `make test'.

;;; Code:

(require 'ert)
(require 'cl-lib)

(defconst tlaplus-test-directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory holding the test suite.")

(defconst tlaplus-test-fixtures
  (expand-file-name "fixtures" tlaplus-test-directory)
  "Directory holding TLA+ fixture files.")

(add-to-list 'load-path (expand-file-name ".." tlaplus-test-directory))

;; `emacs -Q' skips the site files that normally register tree-sitter
;; grammars (e.g. on Nix), so accept an explicit grammar directory.
(when-let* ((dir (getenv "TLAPLUS_TREESIT_DIR")))
  (with-eval-after-load 'treesit
    (add-to-list 'treesit-extra-load-path dir)))

;; Never prompt or touch the user's state while testing.
(setq make-backup-files nil
      create-lockfiles nil)

(defun tlaplus-test-fixture (name)
  "Return the absolute path of fixture NAME."
  (expand-file-name name tlaplus-test-fixtures))

(defmacro tlaplus-test-with-buffer (mode content &rest body)
  "Insert CONTENT in a temp buffer in MODE, then run BODY at point-min.
A `|' in CONTENT marks where point is placed (and is removed)."
  (declare (indent 2) (debug t))
  `(with-temp-buffer
     (insert ,content)
     (funcall ,mode)
     (goto-char (point-min))
     (when (search-forward "|" nil t)
       (delete-char -1))
     (font-lock-ensure)
     ,@body))

(defun tlaplus-test-tools-available-p ()
  "Return non-nil when the TLA+ command line tools are on PATH."
  (and (executable-find "tlc") (executable-find "tlasany")))

(defun tlaplus-test-tex-available-p (&optional svg)
  "Return non-nil if TLATeX and LaTeX can run; with SVG, also dvisvgm."
  (and (tlaplus-test-tools-available-p)
       (executable-find "latex")
       (executable-find "pdflatex")
       (or (not svg)
           (and (executable-find "dvisvgm")
                (executable-find "kpsewhich")
                (not (string-empty-p
                      (string-trim (shell-command-to-string
                                    "kpsewhich standalone.cls"))))))))

(defmacro tlaplus-test-with-tex-cache (&rest body)
  "Run BODY with a private `tlaplus-tex-cache-directory'."
  (declare (indent 0) (debug t))
  `(tlaplus-test-with-temp-dir cache
     (let ((tlaplus-tex-cache-directory cache)
           (tlaplus-tex-style-file nil))
       ,@body)))

(defmacro tlaplus-test-with-temp-dir (var &rest body)
  "Bind VAR to a fresh temporary directory while running BODY."
  (declare (indent 1) (debug t))
  `(let ((,var (file-name-as-directory (make-temp-file "tlaplus-test" t))))
     (unwind-protect (progn ,@body)
       (delete-directory ,var t))))

(provide 'tlaplus-test-helper)
;;; tlaplus-test-helper.el ends here
