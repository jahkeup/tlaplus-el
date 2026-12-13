;;; tlaplus-tex.el --- Typeset TLA+ with TLATeX  -*- lexical-binding: t; -*-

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

;; TLATeX, part of the TLA+ tools, typesets TLA+ and PlusCal as LaTeX.
;; This file builds on its two modes:
;;
;; - `tla2tex.TLA' (the `tlatex' program) typesets a whole module;
;;   `tlaplus-tex-buffer' turns the current spec into a PDF.
;; - `tla2tex.TeX' typesets the tla, pcal and ppcal environments of a
;;   LaTeX file in place, adding a tlatex environment after each one.
;;   `tlaplus-tex-typeset' does this for a piece of TLA+ and returns the
;;   LaTeX, `tlaplus-tex-render' produces an SVG or PDF image of it, and
;;   `tlaplus-tex-process-file' runs it on a LaTeX file (AUCTeX's
;;   "TLATeX" command, see tlaplus-auctex.el).
;;
;; The tlatex environments need TLATeX's style, tlatex.sty.  It ships
;; inside tla2tools.jar, so `tlaplus-tex-style-file' recreates it from
;; the definitions TLATeX writes into stand-alone documents, which works
;; whichever way the tools are installed.  `tlaplus-tex-environment' puts
;; it on TEXINPUTS, and `tlaplus-tex-style-text' can inline it.
;;
;; TLATeX runs LaTeX itself to align its output, so a TeX installation
;; is required (SVG output also needs dvisvgm and the standalone class).

;;; Code:

(require 'tlaplus-core)
(require 'subr-x)

(defcustom tlaplus-tex-latex-command "latex"
  "LaTeX command TLATeX runs to compute alignment."
  :group 'tlaplus
  :type 'string)

(defcustom tlaplus-tex-pdflatex-command "pdflatex"
  "LaTeX command producing PDF, for `tlaplus-tex-buffer' and PDF images."
  :group 'tlaplus
  :type 'string)

(defcustom tlaplus-tex-dvisvgm-program "dvisvgm"
  "The dvisvgm program, used for SVG images."
  :group 'tlaplus
  :type 'string)

(defcustom tlaplus-tex-module-arguments '("-shade")
  "Extra arguments for TLATeX when typesetting a whole module.
For example \"-number\" (number lines) or \"-ptSize\" \"11\"."
  :group 'tlaplus
  :type '(repeat string))

(defcustom tlaplus-tex-style-file nil
  "TLATeX's tlatex.sty, or nil to generate it in `tlaplus-tex-cache-directory'."
  :group 'tlaplus
  :type '(choice (const :tag "Generate" nil) file))

(defcustom tlaplus-tex-cache-directory
  (expand-file-name "tlaplus" (or (bound-and-true-p user-emacs-directory)
                                  temporary-file-directory))
  "Directory holding the generated tlatex.sty."
  :group 'tlaplus
  :type 'directory)

(defcustom tlaplus-tex-render-width "\\linewidth"
  "LaTeX width of the box TLA+ is typeset in for images."
  :group 'tlaplus
  :type 'string)

(define-error 'tlaplus-tex-error "TLATeX failed")

(defvar tlaplus-tex--generating-style nil
  "Non-nil while TLATeX's style is being generated, so it is not needed.")

;;;; Running TeX tools

(defun tlaplus-tex--call (dir program &rest args)
  "Run PROGRAM with ARGS in DIR, with TLATeX's style on TEXINPUTS.
Return the output; signal `tlaplus-tex-error' with it on failure."
  (let ((default-directory (file-name-as-directory dir))
        (process-environment (tlaplus-tex-environment)))
    (tlaplus--with-temp-buffer
      (setq default-directory (file-name-as-directory dir))
      (let ((code (apply #'process-file program nil t nil args)))
        (unless (eql code 0)
          (signal 'tlaplus-tex-error
                  (list (format "%s exited with %s" program code)
                        (string-trim (buffer-string)))))
        (buffer-string)))))

(defun tlaplus-tex--call-tool (dir tool &rest args)
  "Run TLA+ TOOL with ARGS in DIR, see `tlaplus-tex--call'."
  (let* ((default-directory (file-name-as-directory dir))
         (cmd (apply #'tlaplus-tool-command tool args)))
    (apply #'tlaplus-tex--call dir cmd)))

(defmacro tlaplus-tex--with-temp-dir (var &rest body)
  "Bind VAR to a fresh temporary directory for BODY, then delete it."
  (declare (indent 1) (debug t))
  `(let ((,var (file-name-as-directory (make-temp-file "tlaplus-tex-" t))))
     (unwind-protect (progn ,@body)
       (delete-directory ,var t))))

;;;; TLATeX's style

(defconst tlaplus-tex--probe-module
  "---- MODULE TLAplusTeXProbe ----\nProbe == TRUE\n====\n"
  "A module whose stand-alone typesetting carries TLATeX's style.")

(defun tlaplus-tex--extract-style (tex)
  "Return the style TLATeX inlined into the stand-alone document TEX."
  (with-temp-buffer
    (insert tex)
    (goto-char (point-min))
    (let ((start (and (re-search-forward "^\\\\usepackage{latexsym}" nil t)
                      (match-beginning 0)))
          (end (and (re-search-forward "^\\\\begin{document}" nil t)
                    (match-beginning 0))))
      (unless (and start end)
        (signal 'tlaplus-tex-error
                (list "Unexpected TLATeX output; set `tlaplus-tex-style-file'")))
      (buffer-substring-no-properties start end))))

(defun tlaplus-tex-style-file ()
  "Return TLATeX's tlatex.sty, generating it when necessary.
Uses `tlaplus-tex-style-file' when set.  Otherwise the style TLATeX
writes into a stand-alone document is saved as tlatex.sty in
`tlaplus-tex-cache-directory', which is identical to the file shipped
in tla2tools.jar."
  (if tlaplus-tex-style-file
      (expand-file-name tlaplus-tex-style-file)
    (let ((file (expand-file-name "tlatex.sty" tlaplus-tex-cache-directory)))
      (unless (file-exists-p file)
        (tlaplus-tex--with-temp-dir dir
          (write-region tlaplus-tex--probe-module nil
                        (expand-file-name "TLAplusTeXProbe.tla" dir) nil 'silent)
          (let ((tlaplus-tex--generating-style t))
            (tlaplus-tex--call-tool dir 'tex "-latexCommand" tlaplus-tex-latex-command
                                    "TLAplusTeXProbe.tla"))
          (let ((style (tlaplus-tex--extract-style
                        (with-temp-buffer
                          (insert-file-contents
                           (expand-file-name "TLAplusTeXProbe.tex" dir))
                          (buffer-string)))))
            (make-directory tlaplus-tex-cache-directory t)
            (with-temp-file file
              (insert "% tlatex.sty, regenerated by tlaplus.el from TLATeX's output.\n"
                      style)))))
      file)))

(defun tlaplus-tex-style-text ()
  "Return the text of TLATeX's style, for inlining into a preamble."
  (with-temp-buffer
    (insert-file-contents (tlaplus-tex-style-file))
    (buffer-string)))

(defun tlaplus-tex-environment ()
  "Return `process-environment' with TLATeX's style on TEXINPUTS.
The trailing separator keeps TeX's default search path."
  (if tlaplus-tex--generating-style
      process-environment
    (tlaplus-tex--style-environment)))

(defun tlaplus-tex--style-environment ()
  "Return `process-environment' with the style's directory on TEXINPUTS."
  (let* ((dir (directory-file-name
               (file-local-name (file-name-directory (tlaplus-tex-style-file)))))
         (old (getenv "TEXINPUTS")))
    (cons (concat "TEXINPUTS=" dir path-separator
                  (if (and old (not (string-empty-p old)))
                      old
                    ""))
          process-environment)))

;;;; Typesetting pieces of TLA+

(defun tlaplus-tex--environment-name (kind)
  "Return the LaTeX environment for KIND (`tla', `pcal' or `ppcal')."
  (pcase kind
    ((or 'nil 'tla) "tla")
    ('pcal "pcal")
    ('ppcal "ppcal")
    (_ (error "Unknown TLATeX kind: %S" kind))))

(defun tlaplus-tex-typeset (source &optional kind)
  "Typeset SOURCE with TLATeX and return the LaTeX for it.
SOURCE is TLA+ (a fragment or a whole module) or, with KIND `pcal' or
`ppcal', a PlusCal algorithm in C or P syntax.  The result is a tlatex
environment, which needs TLATeX's style (see `tlaplus-tex-style-file')."
  (let ((env (tlaplus-tex--environment-name kind)))
    (tlaplus-tex--with-temp-dir dir
      (let ((doc (expand-file-name "tlaplus.tex" dir)))
        (write-region (concat "\\documentclass{article}\n\\usepackage{tlatex}\n"
                              "\\begin{document}\n"
                              "\\begin{" env "}\n" (string-trim-right source) "\n"
                              "\\end{" env "}\n\\end{document}\n")
                      nil doc nil 'silent)
        (tlaplus-tex--call-tool dir 'tex-embed "-latexCommand" tlaplus-tex-latex-command
                                "tlaplus.tex")
        (with-temp-buffer
          (insert-file-contents doc)
          (goto-char (point-min))
          (if-let* ((beg (and (search-forward "\n\\begin{tlatex}" nil t)
                              (1+ (match-beginning 0))))
                    (end (search-forward "\n\\end{tlatex}" nil t)))
              (buffer-substring-no-properties beg end)
            (signal 'tlaplus-tex-error
                    (list "TLATeX produced no typeset block" (buffer-string)))))))))

(defun tlaplus-tex-standalone-document (latex)
  "Return a stand-alone LaTeX document showing the typeset LATEX."
  (concat "\\documentclass[border=2pt]{standalone}\n\\usepackage{tlatex}\n"
          "\\begin{document}\n\\begin{minipage}{" tlaplus-tex-render-width "}\n"
          latex "\n\\end{minipage}\n\\end{document}\n"))

(defun tlaplus-tex-render (source file &optional kind)
  "Typeset SOURCE (see `tlaplus-tex-typeset' for KIND) as an image in FILE.
The format follows FILE's extension: svg (latex and dvisvgm) or pdf.
Return FILE."
  (let* ((file (expand-file-name file))
         (ext (downcase (or (file-name-extension file) ""))))
    (unless (member ext '("svg" "pdf"))
      (user-error "TLATeX images can be .svg or .pdf, not %s" file))
    (let ((latex (tlaplus-tex-typeset source kind)))
      (tlaplus-tex--with-temp-dir dir
        (write-region (tlaplus-tex-standalone-document latex) nil
                      (expand-file-name "image.tex" dir) nil 'silent)
        (pcase ext
          ("svg"
           (tlaplus-tex--call dir tlaplus-tex-latex-command
                              "-interaction=nonstopmode" "image.tex")
           (tlaplus-tex--call dir tlaplus-tex-dvisvgm-program "--no-fonts" "--exact-bbox"
                              "-o" "image.svg" "image.dvi")
           (copy-file (expand-file-name "image.svg" dir) file t))
          ("pdf"
           (tlaplus-tex--call dir tlaplus-tex-pdflatex-command
                              "-interaction=nonstopmode" "image.tex")
           (copy-file (expand-file-name "image.pdf" dir) file t)))))
    file))

;;;; LaTeX files and whole modules

;;;###autoload
(defun tlaplus-tex-process-file (file)
  "Typeset the tla, pcal and ppcal environments of the LaTeX FILE in place.
Each is followed by a tlatex environment holding its typeset form, as
TLATeX's LaTeX mode does; existing ones are replaced.  TLATeX's own
scratch files are kept out of FILE's directory."
  (interactive (list (or buffer-file-name (read-file-name "LaTeX file: "))))
  (let* ((file (expand-file-name file))
         (buf (find-buffer-visiting file)))
    (when (and buf (buffer-modified-p buf))
      (with-current-buffer buf (save-buffer)))
    (tlaplus-tex--with-temp-dir dir
      (let ((copy (expand-file-name (file-name-nondirectory file) dir)))
        (copy-file file copy)
        (tlaplus-tex--call-tool dir 'tex-embed "-latexCommand" tlaplus-tex-latex-command
                                (file-name-nondirectory file))
        (copy-file copy file t)))
    (when buf
      (with-current-buffer buf (revert-buffer t t t)))
    (when (called-interactively-p 'any)
      (message "TLATeX typeset %s" (file-name-nondirectory file)))
    file))

;;;###autoload
(defun tlaplus-tex-buffer (&optional output)
  "Typeset the current TLA+ module as a PDF and show it.
The PDF is written to OUTPUT, by default the module's name with .pdf in
a temporary directory, so the spec's directory is left untouched.
Options come from `tlaplus-tex-module-arguments'."
  (interactive)
  (unless buffer-file-name (user-error "Buffer is not visiting a file"))
  (let* ((module (file-name-base buffer-file-name))
         (output (expand-file-name
                  (or output
                      (expand-file-name (concat module ".pdf")
                                        (make-temp-file "tlaplus-pdf-" t))))))
    (save-restriction
      (widen)
      (let ((source (buffer-substring-no-properties (point-min) (point-max))))
        (tlaplus-tex--with-temp-dir dir
          (write-region source nil (expand-file-name (concat module ".tla") dir)
                        nil 'silent)
          (apply #'tlaplus-tex--call-tool dir 'tex
                 (append tlaplus-tex-module-arguments
                         (list "-latexCommand" tlaplus-tex-pdflatex-command
                               "-latexOutputExt" "pdf" "-nops"
                               (concat module ".tla"))))
          (copy-file (expand-file-name (concat module ".pdf") dir) output t))))
    (when (called-interactively-p 'any)
      (find-file-other-window output))
    output))

(provide 'tlaplus-tex)
;;; tlaplus-tex.el ends here
