;;; tlaplus-cfg-mode.el --- Major mode for TLC model configuration files  -*- lexical-binding: t; -*-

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

;; `tlaplus-cfg-mode' edits TLC configuration files (MC.cfg and
;; friends).  Because ".cfg" is a generic extension the mode is selected
;; through `magic-mode-alist' only when the file looks like a TLC model:
;; it sits next to a .tla file of the same name, names its spec in a
;; "\* tlaplus-spec: Spec.tla" comment, or starts with a TLC keyword.
;;
;; The file also provides a small parser, `tlaplus-cfg-sections', used
;; to list a model's invariants and properties and to derive models that
;; check a single assertion.

;;; Code:

(require 'tlaplus-core)
(require 'tlaplus-mode)

(declare-function tlaplus-test-dwim "tlaplus-project")
(declare-function tlaplus-check-assertion "tlaplus-project")

(defconst tlaplus-cfg-keywords
  '("CONSTANT" "CONSTANTS" "INIT" "NEXT" "SPECIFICATION" "INVARIANT"
    "INVARIANTS" "PROPERTY" "PROPERTIES" "CONSTRAINT" "CONSTRAINTS"
    "ACTION_CONSTRAINT" "ACTION_CONSTRAINTS" "SYMMETRY" "VIEW"
    "CHECK_DEADLOCK" "POSTCONDITION" "ALIAS")
  "Keywords of the TLC configuration language.")

(defconst tlaplus-cfg--keyword-re
  (concat "\\_<" (regexp-opt tlaplus-cfg-keywords t) "\\_>")
  "Regexp matching a TLC configuration keyword.")

(defconst tlaplus-cfg--spec-comment-re
  "tlaplus-spec:[ \t]*\\([^ \t\n*)]+\\)"
  "Regexp matching a comment naming the spec checked by a model.")

;;;; Detection

;;;###autoload
(defun tlaplus-cfg-file-p ()
  "Return non-nil when the current buffer is a TLC model file.
Intended for `magic-mode-alist'; point is at the start of the buffer."
  (and buffer-file-name
       (string-match-p "\\.cfg\\'" buffer-file-name)
       (or (file-exists-p (concat (file-name-sans-extension buffer-file-name)
                                  ".tla"))
           (save-excursion
             (save-match-data
               (let ((case-fold-search nil))
                 (goto-char (point-min))
                 (or (re-search-forward tlaplus-cfg--spec-comment-re 4096 t)
                     (tlaplus-cfg--starts-with-keyword-p))))))))

(defun tlaplus-cfg--starts-with-keyword-p ()
  "Return non-nil if the first token after point is a TLC keyword."
  (with-syntax-table tlaplus-mode-syntax-table
    (let ((done nil))
      (while (not done)
        (skip-chars-forward " \t\n")
        (cond ((looking-at-p "\\\\\\*") (forward-line 1))
              ((looking-at-p "(\\*") (unless (forward-comment 1)
                                        (goto-char (point-max))))
              (t (setq done t)))))
    (looking-at-p tlaplus-cfg--keyword-re)))

;;;###autoload
(add-to-list 'magic-mode-alist '(tlaplus-cfg-file-p . tlaplus-cfg-mode))

;;;; Parsing

(defun tlaplus-cfg--normalize (keyword)
  "Return the canonical symbol for configuration KEYWORD."
  (pcase keyword
    ((or "CONSTANT" "CONSTANTS") 'constants)
    ((or "INVARIANT" "INVARIANTS") 'invariants)
    ((or "PROPERTY" "PROPERTIES") 'properties)
    ((or "CONSTRAINT" "CONSTRAINTS") 'constraints)
    ((or "ACTION_CONSTRAINT" "ACTION_CONSTRAINTS") 'action-constraints)
    (_ (intern (downcase (replace-regexp-in-string "_" "-" keyword))))))

(defun tlaplus-cfg--keyword-positions ()
  "Return a list of (KEYWORD BEG END) for keywords in the buffer."
  (save-excursion
    (save-match-data
      (let ((case-fold-search nil) found)
        (goto-char (point-min))
        (while (re-search-forward tlaplus-cfg--keyword-re nil t)
          (let ((kw (match-string-no-properties 1))
                (beg (match-beginning 0))
                (end (match-end 0)))
            (unless (nth 8 (tlaplus--ppss beg))
              (push (list kw beg end) found))))
        (nreverse found)))))

(defun tlaplus-cfg--strip-comments (beg end)
  "Return the text between BEG and END with comments removed."
  (let ((pieces nil) (pos beg))
    (save-excursion
      (goto-char beg)
      (while (< (point) end)
        (let ((ppss (tlaplus--ppss (point))))
          (if (nth 4 ppss)
              (progn
                (push (buffer-substring-no-properties pos (nth 8 ppss)) pieces)
                (goto-char (nth 8 ppss))
                (forward-comment 1)
                (setq pos (min (point) end)))
            (forward-char 1))))
      (push (buffer-substring-no-properties pos (min (point) end)) pieces))
    (apply #'concat (nreverse pieces))))

(defun tlaplus-cfg--prepare-buffer ()
  "Give the current buffer the TLA+ syntax needed for parsing."
  (unless (derived-mode-p 'tlaplus-cfg-mode)
    (set-syntax-table tlaplus-mode-syntax-table)
    (setq-local syntax-propertize-function #'tlaplus-syntax-propertize)))

(defun tlaplus-cfg-sections (&optional source)
  "Parse the TLC configuration in SOURCE into sections.
SOURCE is a buffer, a file name or nil for the current buffer.  Return
a list of (KEY KEYWORD BODY) in file order, where KEY is a canonical
symbol such as `invariants', KEYWORD the keyword as written and BODY
the section text with comments removed."
  (cond
   ((bufferp source) (with-current-buffer source (tlaplus-cfg-sections)))
   ((stringp source)
    (with-temp-buffer
      (insert-file-contents source)
      (tlaplus-cfg--prepare-buffer)
      (tlaplus-cfg-sections)))
   (t
    (let* ((kws (tlaplus-cfg--keyword-positions))
           (sections nil))
      (while kws
        (pcase-let* ((`(,kw ,_beg ,end) (car kws))
                     (next (or (nth 1 (cadr kws)) (point-max))))
          (push (list (tlaplus-cfg--normalize kw) kw
                      (string-trim (tlaplus-cfg--strip-comments end next)))
                sections))
        (setq kws (cdr kws)))
      (nreverse sections)))))

(defun tlaplus-cfg-names (sections key)
  "Return the operator names listed under KEY in parsed SECTIONS."
  (let (names)
    (dolist (s sections)
      (when (eq (car s) key)
        (dolist (tok (split-string (nth 2 s) "[ \t\n,]+" t))
          (push tok names))))
    (nreverse names)))

(defun tlaplus-cfg-assertions (&optional source)
  "Return the invariants and properties checked by the model in SOURCE.
Each element is (KIND . NAME) where KIND is `invariant' or `property'."
  (let ((sections (tlaplus-cfg-sections source)))
    (append
     (mapcar (lambda (n) (cons 'invariant n))
             (tlaplus-cfg-names sections 'invariants))
     (mapcar (lambda (n) (cons 'property n))
             (tlaplus-cfg-names sections 'properties)))))

(defun tlaplus-cfg-render (sections)
  "Render parsed SECTIONS back into TLC configuration text."
  (mapconcat (lambda (s)
               (let ((body (nth 2 s)))
                 (if (string-empty-p body)
                     (nth 1 s)
                   (concat (nth 1 s)
                           (if (string-search "\n" body) "\n" " ")
                           body))))
             sections "\n"))

(defun tlaplus-cfg-with-assertion (sections kind name)
  "Return SECTIONS checking only the assertion NAME of KIND.
KIND is `invariant' or `property'.  All other invariants and
properties are dropped; everything else is kept."
  (append (seq-remove (lambda (s) (memq (car s) '(invariants properties)))
                      sections)
          (list (pcase kind
                  ('invariant (list 'invariants "INVARIANT" name))
                  ('property (list 'properties "PROPERTY" name))
                  (_ (error "Unknown assertion kind: %S" kind))))))

(defun tlaplus-cfg-spec-file (cfg-file)
  "Return the spec (.tla) checked by the model CFG-FILE, or nil.
Honors a \"\\* tlaplus-spec: Spec.tla\" comment, relative to the
model's directory, and otherwise uses the .tla file of the same name."
  (let* ((dir (file-name-directory (expand-file-name cfg-file)))
         (declared
          (with-temp-buffer
            (insert-file-contents cfg-file nil 0 4096)
            (goto-char (point-min))
            (when (re-search-forward tlaplus-cfg--spec-comment-re nil t)
              (match-string-no-properties 1))))
         (candidate (if declared
                        (expand-file-name
                         (if (string-suffix-p ".tla" declared)
                             declared
                           (concat declared ".tla"))
                         dir)
                      (concat (file-name-sans-extension
                               (expand-file-name cfg-file))
                              ".tla"))))
    (and (file-exists-p candidate) candidate)))

;;;; Editing

(defvar tlaplus-cfg-font-lock-keywords
  `((,tlaplus-cfg--keyword-re . font-lock-keyword-face)
    (,(regexp-opt '("TRUE" "FALSE") 'symbols) . font-lock-constant-face)
    (,(rx symbol-start (+ digit) symbol-end) . 'font-lock-number-face)
    (,(rx (or "<-" "=")) . 'font-lock-operator-face)
    ;; Constant assignments: Name = value and Name <- Op.
    (,(rx symbol-start (group (+ (in "A-Za-z0-9_"))) (* blank) (or "=" "<-"))
     1 font-lock-variable-name-face)
    ;; Operator references after definition-valued keywords.
    (,(rx symbol-start
          (or "INIT" "NEXT" "SPECIFICATION" "INVARIANT" "INVARIANTS"
              "PROPERTY" "PROPERTIES" "CONSTRAINT" "CONSTRAINTS"
              "ACTION_CONSTRAINT" "ACTION_CONSTRAINTS" "SYMMETRY" "VIEW"
              "POSTCONDITION" "ALIAS")
          symbol-end)
     (,(rx symbol-start (+ (in "A-Za-z0-9_")) symbol-end)
      (save-excursion
        (if (re-search-forward tlaplus-cfg--keyword-re nil t)
            (match-beginning 0)
          (point-max)))
      nil
      (0 (unless (nth 8 (tlaplus--ppss (match-beginning 0)))
           font-lock-function-name-face)))))
  "Font-lock keywords for `tlaplus-cfg-mode'.")

(defun tlaplus-cfg-indent-line ()
  "Indent a line of a TLC configuration file."
  (interactive)
  (let ((col (save-excursion
               (back-to-indentation)
               (cond ((nth 8 (tlaplus--ppss (point))) nil)
                     ((let ((case-fold-search nil))
                        (looking-at-p tlaplus-cfg--keyword-re))
                      0)
                     ((bobp) 0)
                     (t tlaplus-indent-offset)))))
    (if col
        (save-excursion (indent-line-to col))
      'noindent)
    (when (< (current-column) (current-indentation))
      (back-to-indentation))))

(defun tlaplus-cfg-completion-at-point ()
  "Complete TLC keywords and definitions of the model's spec."
  (let* ((end (point))
         (beg (save-excursion (skip-chars-backward "A-Za-z0-9_") (point))))
    (when (and (< beg end) (not (nth 8 (tlaplus--ppss (point)))))
      (let ((defs (when-let* ((file buffer-file-name)
                              (spec (tlaplus-cfg-spec-file file)))
                    (mapcar #'car (tlaplus--definitions-in-file spec)))))
        (list beg end
              (completion-table-dynamic
               (lambda (_) (delete-dups (append tlaplus-cfg-keywords defs))))
              :exclusive 'no)))))

(defvar tlaplus-cfg-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'tlaplus-test-dwim)
    (define-key map (kbd "C-c C-a") #'tlaplus-check-assertion)
    (define-key map (kbd "C-c C-o") #'ff-find-other-file)
    (define-key map (kbd "C-c C-t") 'tlaplus-command-map)
    map)
  "Keymap for `tlaplus-cfg-mode'.")

;;;###autoload
(define-derived-mode tlaplus-cfg-mode prog-mode "TLC-cfg"
  "Major mode for TLC model configuration files.

\\{tlaplus-cfg-mode-map}"
  :group 'tlaplus
  :syntax-table tlaplus-mode-syntax-table
  (setq-local syntax-propertize-function #'tlaplus-syntax-propertize)
  (setq-local font-lock-defaults '(tlaplus-cfg-font-lock-keywords nil nil))
  (setq-local indent-line-function #'tlaplus-cfg-indent-line)
  (setq-local comment-start "\\* ")
  (setq-local comment-end "")
  (setq-local comment-start-skip "\\(?:(\\*+\\|\\\\\\*+\\)[ \t]*")
  (setq-local ff-other-file-alist tlaplus-other-file-alist)
  (setq-local imenu-generic-expression
              `((nil ,(concat "^" tlaplus-cfg--keyword-re) 1)))
  (add-hook 'completion-at-point-functions
            #'tlaplus-cfg-completion-at-point nil t))

(provide 'tlaplus-cfg-mode)
;;; tlaplus-cfg-mode.el ends here
