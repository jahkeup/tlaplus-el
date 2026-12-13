;;; tlaplus-auctex.el --- AUCTeX support for TLATeX documents  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Jacob Vallejo

;; Author: Jacob Vallejo <jake@jahkeup.com>
;; Assisted-by: Claude Code:claude-opus-5-5
;; URL: https://github.com/jahkeup/tlaplus-el

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; LaTeX documents can embed TLA+ with TLATeX's tlatex package:
;;
;;   \usepackage{tlatex}
;;   ...
;;   \begin{tla}
;;   Next == /\ x' = x + 1
;;   \end{tla}
;;
;; TLATeX then adds a typeset tlatex environment after each tla, pcal
;; and ppcal environment.  With AUCTeX this file provides:
;;
;; - a style hook for the tlatex package: its environments are known to
;;   `LaTeX-environment' and the TLA+ ones are verbatim, so AUCTeX does
;;   not fontify, fill or indent their contents as LaTeX;
;; - a "TLATeX" entry in `TeX-command-list' (C-c C-c TLATeX) that
;;   typesets the master file's environments in place, and puts
;;   tlatex.sty next to it so the following LaTeX run finds it.
;;
;; Enable it from `LaTeX-mode-hook', so it is set up when AUCTeX opens
;; a LaTeX document:
;;
;;   (add-hook \='LaTeX-mode-hook #\='tlaplus-auctex-setup)
;;
;; AUCTeX runs the hook before it applies a document's styles, so the
;; style hook is in place when \usepackage{tlatex} is seen.

;;; Code:

(require 'tlaplus-tex)

(defvar TeX-command-list)
(defvar LaTeX-verbatim-environments-local)
(declare-function TeX-add-style-hook "tex" (style hook &optional dialect-expr))
(declare-function TeX-master-file "tex" (&optional extension nondirectory ask))
(declare-function TeX-master-directory "tex" ())
(declare-function LaTeX-add-environments "latex" (&rest environments))

(defcustom tlaplus-auctex-copy-style t
  "Non-nil means the TLATeX command puts tlatex.sty beside the document.
LaTeX needs the style to typeset tlatex environments.  The copy is only
written when the document's directory has none."
  :group 'tlaplus
  :type 'boolean)

(defconst tlaplus-auctex-environments '("tla" "pcal" "ppcal")
  "Environments holding TLA+ or PlusCal source for TLATeX.")

(defun tlaplus-auctex-style-hook ()
  "AUCTeX style hook for TLATeX's tlatex package."
  (apply #'LaTeX-add-environments "tlatex" tlaplus-auctex-environments)
  (setq-local LaTeX-verbatim-environments-local
              (seq-union LaTeX-verbatim-environments-local
                         tlaplus-auctex-environments)))

(defun tlaplus-auctex-install-style (directory)
  "Copy TLATeX's style into DIRECTORY unless it already has a tlatex.sty."
  (let ((target (expand-file-name "tlatex.sty" directory)))
    (unless (file-exists-p target)
      (copy-file (tlaplus-tex-style-file) target))
    target))

(defun tlaplus-auctex-run-tlatex (_name _command file)
  "Typeset the tla environments of the master FILE (AUCTeX command hook)."
  (let* ((tex (expand-file-name (TeX-master-file "tex") (TeX-master-directory)))
         (tex (if (file-exists-p tex) tex (expand-file-name (concat file ".tex")))))
    (when tlaplus-auctex-copy-style
      (tlaplus-auctex-install-style (file-name-directory tex)))
    (condition-case err
        (progn (tlaplus-tex-process-file tex)
               (message "TLATeX typeset %s; run LaTeX next"
                        (file-name-nondirectory tex)))
      (tlaplus-tex-error
       (with-current-buffer (get-buffer-create "*tlaplus-tlatex*")
         (let ((inhibit-read-only t))
           (erase-buffer)
           (insert (mapconcat (lambda (x) (format "%s" x)) (cdr err) "\n\n")))
         (special-mode)
         (display-buffer (current-buffer)))
       (message "TLATeX failed, see *tlaplus-tlatex*")))
    nil))

(defconst tlaplus-auctex-command
  '("TLATeX" "tlatex %t" tlaplus-auctex-run-tlatex nil (latex-mode LaTeX-mode)
    :help "Typeset tla, pcal and ppcal environments with TLATeX")
  "The `TeX-command-list' entry running TLATeX.")

;;;###autoload
(defun tlaplus-auctex-setup ()
  "Register TLATeX's style hook and command with AUCTeX.
Intended for `LaTeX-mode-hook'; running it again changes nothing."
  (TeX-add-style-hook "tlatex" #'tlaplus-auctex-style-hook :latex)
  (unless (assoc (car tlaplus-auctex-command) TeX-command-list)
    (setq TeX-command-list (append TeX-command-list
                                   (list tlaplus-auctex-command)))))

(provide 'tlaplus-auctex)
;;; tlaplus-auctex.el ends here
