;;; ob-tlaplus.el --- Org Babel support for TLA+  -*- lexical-binding: t; -*-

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

;; Evaluate tlaplus (or tla) source blocks with C-c C-c.  The :action
;; header argument says what to do with the block:
;;
;;   check      (default) model check it with TLC or another checker
;;   parse      report the parser's (SANY's) errors
;;   translate  return the module with its PlusCal algorithm translated
;;   typeset    typeset it with TLATeX: LaTeX, or an image with :file
;;   inductive  check with Apalache that :invariant is inductive (and
;;              implies :safety, if given)
;;
;; A block holds a whole module or a fragment; fragments are wrapped in
;; a module named by :module (default "Spec"), extending :extends.
;; Checking takes the model from :cfg, which names a tlaplus-cfg block
;; or a .cfg file (default: MODULE.cfg next to the Org file), and
;; accepts :invariant (check only that invariant or property), :checker,
;; :args, :length (the bound of bounded checkers such as Apalache),
;; :var NAME=VALUE (set the model's constant NAME; strings are TLA+
;; expressions) and :report (summary, table, trace or output).  tlaplus-cfg
;; blocks can be evaluated too, given the spec with :spec.
;;
;;   #+name: counter-model
;;   #+begin_src tlaplus-cfg
;;   CONSTANT Max = 3
;;   SPECIFICATION Spec
;;   INVARIANT TypeOK
;;   #+end_src
;;
;;   #+begin_src tlaplus :cfg counter-model :module Counter :cache yes
;;   ---- MODULE Counter ----
;;   ...
;;   #+end_src
;;
;; Results are ordinary Babel results, so :cache yes keeps them (and
;; exports reuse them) until the block or its header arguments change.
;; Modules beside the Org file can be extended or instanced.
;;
;; For export, :action typeset with ":results latex" yields TLATeX's
;; LaTeX, and with ":results file :file spec.svg" (or .pdf) an image for
;; HTML and other back-ends.  LaTeX exports that use typeset blocks get TLATeX's style
;; inlined, so the .tex is self-contained.

;;; Code:

(require 'ob)
(require 'org-src)
(require 'ox)
(require 'tlaplus-core)
(require 'tlaplus-backend)
(require 'tlaplus-tlc)
(require 'tlaplus-cfg-mode)
(require 'tlaplus-flymake)
(require 'tlaplus-pcal)
(require 'tlaplus-tex)

(declare-function tlaplus-inductive-models "tlaplus-apalache")

(defvar org-babel-default-header-args:tlaplus '((:action . "check"))
  "Default header arguments of tlaplus blocks.")

(defvar org-babel-default-header-args:tla org-babel-default-header-args:tlaplus
  "Default header arguments of tla blocks.")

(defvar org-babel-default-header-args:tlaplus-cfg '((:action . "check"))
  "Default header arguments of tlaplus-cfg blocks.")

(defvar org-babel-header-args:tlaplus
  '((action . ((check parse translate typeset inductive)))
    (cfg . :any) (module . :any) (extends . :any) (invariant . :any)
    (safety . :any) (length . :any)
    (checker . :any) (args . :any) (kind . ((tla pcal ppcal)))
    (report . ((summary table trace output))))
  "Header arguments specific to tlaplus blocks.")

(defvar org-babel-header-args:tla org-babel-header-args:tlaplus
  "Header arguments specific to tla blocks.")

(add-to-list 'org-src-lang-modes '("tla" . tlaplus))

;;;; Header arguments

(defun tlaplus-ob--param (params key &optional default)
  "Return header argument KEY of PARAMS as a string, or DEFAULT."
  (let ((v (cdr (assq key params))))
    (cond ((null v) default)
          ((stringp v) v)
          (t (format "%s" v)))))

(defun tlaplus-ob--symbol (params key default)
  "Return header argument KEY of PARAMS as a symbol, or DEFAULT."
  (let ((v (tlaplus-ob--param params key)))
    (if v (intern v) default)))

(defconst tlaplus-ob--module-re "^-\\{4,\\}[ \t]*MODULE[ \t]+\\([A-Za-z0-9_]+\\)"
  "Regexp matching a module header; group 1 is the name.")

(defun tlaplus-ob--module-name (body params)
  "Return the module name of BODY, else :module of PARAMS, else \"Spec\"."
  (or (and (string-match tlaplus-ob--module-re body) (match-string 1 body))
      (tlaplus-ob--param params :module)
      "Spec"))

(defun tlaplus-ob--wrapped-lines (body params)
  "Return the number of lines put before BODY when wrapping it per PARAMS."
  (cond ((string-match-p tlaplus-ob--module-re body) 0)
        ((tlaplus-ob--param params :extends) 2)
        (t 1)))

(defun tlaplus-ob--module-source (body params)
  "Return BODY as a complete module, wrapping a fragment per PARAMS."
  (if (string-match-p tlaplus-ob--module-re body)
      body
    (let ((module (tlaplus-ob--module-name body params))
          (extends (tlaplus-ob--param params :extends)))
      (concat "---- MODULE " module " ----\n"
              (if extends (concat "EXTENDS " extends "\n") "")
              (string-trim-right body) "\n====\n"))))

(defun tlaplus-ob--block-or-file (ref what)
  "Return the text of REF: a named Org block, else a file.
WHAT describes REF in errors."
  (or (save-excursion
        (when-let* ((pos (org-babel-find-named-block ref)))
          (goto-char pos)
          (org-babel-expand-noweb-references (org-babel-get-src-block-info t))))
      (let ((file (expand-file-name ref)))
        (and (file-readable-p file)
             (with-temp-buffer (insert-file-contents file) (buffer-string))))
      (user-error "No %s block or file named %s" what ref)))

(defun tlaplus-ob--tla-value (value)
  "Return VALUE, a Babel variable, as a TLA+ expression.
Numbers are written as numbers; strings are taken as TLA+ expressions,
so :var Procs=\"{p1, p2}\" assigns a set."
  (if (numberp value) (number-to-string value) (format "%s" value)))

(defun tlaplus-ob--apply-vars (sections params)
  "Return the configuration SECTIONS with the :var of PARAMS as constants.
Each variable replaces the constant of that name (Name = value or
Name <- Op) wherever the model assigns it, or adds the assignment."
  (let ((vars (org-babel--get-vars params)))
    (if (null vars)
        sections
      (let ((sections
             (delq nil
                   (mapcar
                    (lambda (s)
                      (if (not (eq (car s) 'constants))
                          s
                        (let ((body (nth 2 s)))
                          (dolist (v vars)
                            (setq body (replace-regexp-in-string
                                        (concat "\\_<" (regexp-quote (symbol-name (car v)))
                                                "\\_>[ \t]*\\(?:=\\|<-\\)[^\n]*")
                                        "" body t t)))
                          (setq body (string-trim body))
                          (and (not (string-empty-p body))
                               (list (car s) (nth 1 s) body)))))
                    sections))))
        (append sections
                (list (list 'constants "CONSTANTS"
                            (mapconcat (lambda (v)
                                         (format "%s = %s" (car v)
                                                 (tlaplus-ob--tla-value (cdr v))))
                                       vars "\n"))))))))

(defun tlaplus-ob--model-sections (params module &optional cfg-text)
  "Return the parsed model for MODULE from PARAMS (or CFG-TEXT), with :var."
  ;; Resolve :cfg here, in the Org buffer, where named blocks live.
  (let ((text (or cfg-text (tlaplus-ob--cfg-text params module))))
    (tlaplus-ob--apply-vars
     (with-temp-buffer
       (insert text)
       (tlaplus-cfg--prepare-buffer)
       (tlaplus-cfg-sections))
     params)))

(defun tlaplus-ob--cfg-text (params module)
  "Return the TLC configuration for MODULE from PARAMS."
  (if-let* ((ref (tlaplus-ob--param params :cfg)))
      (tlaplus-ob--block-or-file ref "tlaplus-cfg")
    (let ((file (expand-file-name (concat module ".cfg"))))
      (if (file-readable-p file)
          (with-temp-buffer (insert-file-contents file) (buffer-string))
        (user-error "Give the model with :cfg (a tlaplus-cfg block or a file)")))))

(defmacro tlaplus-ob--with-module (spec body params &rest forms)
  "Write BODY as a module in a temporary directory and run FORMS.
SPEC is bound to the module file; PARAMS give its name.  The Org file's
directory is a module directory, so sibling modules resolve."
  (declare (indent 3) (debug t))
  (let ((dir (make-symbol "dir")))
    `(let* ((,dir (file-name-as-directory (make-temp-file "tlaplus-ob-" t)))
            (tlaplus-library-path (cons (directory-file-name
                                         (expand-file-name default-directory))
                                        tlaplus-library-path))
            (,spec (expand-file-name
                    (concat (tlaplus-ob--module-name ,body ,params) ".tla") ,dir)))
       (unwind-protect
           (progn
             (write-region (tlaplus-ob--module-source ,body ,params) nil ,spec
                           nil 'silent)
             ,@forms)
         (delete-directory ,dir t)))))

;;;; Reports

(defun tlaplus-ob--trace (output)
  "Return the error trace of TLC OUTPUT, or nil."
  (when (string-match (rx bol "Error: The "
                          (or "behavior up to this point is:"
                              "following behavior constitutes a counter-example:")
                          "\n")
                      output)
    (let* ((start (match-end 0))
           (end (if (string-match (rx bol (or (seq (+ digit) " states generated")
                                              "Finished"))
                                  output start)
                    (match-beginning 0)
                  (length output))))
      (string-trim (substring output start end)))))

(defun tlaplus-ob--result-line (result)
  "Return a one-line summary of RESULT."
  (let ((name (tlaplus-model-display-name (tlaplus-result-model result))))
    (pcase (tlaplus-result-status result)
      ('pass (format "PASS %s%s" name
                     (cond ((tlaplus-result-distinct result)
                            (format ": %d distinct states" (tlaplus-result-distinct result)))
                           ((tlaplus-result-message result)
                            (concat ": " (tlaplus-result-message result)))
                           (t ""))))
      (status (format "%s %s: %s" (upcase (symbol-name status)) name
                      (or (tlaplus-result-message result) ""))))))

(defun tlaplus-ob--report (result output report)
  "Format RESULT (with checker OUTPUT) as REPORT."
  (pcase report
    ('summary (tlaplus-ob--result-line result))
    ('table `(("Model" "Status" "Distinct states" "Message")
              hline
              (,(tlaplus-model-display-name (tlaplus-result-model result))
               ,(symbol-name (tlaplus-result-status result))
               ,(or (tlaplus-result-distinct result) "")
               ,(or (tlaplus-result-message result) ""))))
    ('trace (or (tlaplus-ob--trace output) (tlaplus-ob--result-line result)))
    ('output (string-trim output))
    (_ (user-error "Unknown :report %s (summary, table, trace or output)" report))))

;;;; Actions

(defun tlaplus-ob-check (body params &optional cfg-text)
  "Model check the module BODY according to PARAMS; return the report.
CFG-TEXT is the configuration, by default from :cfg."
  (tlaplus-ob--with-module spec body params
    (let* ((module (file-name-base spec))
           (cfg (concat (file-name-sans-extension spec) ".cfg"))
           ;; Resolved here, in the Org buffer, where named blocks live.
           (sections (tlaplus-ob--model-sections params module cfg-text))
           (invariant (tlaplus-ob--param params :invariant))
           (sections (if invariant
                         (tlaplus-cfg-with-assertion
                          sections
                          (or (car (rassoc invariant
                                           (append
                                            (mapcar (lambda (n) (cons 'invariant n))
                                                    (tlaplus-cfg-names sections 'invariants))
                                            (mapcar (lambda (n) (cons 'property n))
                                                    (tlaplus-cfg-names sections 'properties)))))
                              'invariant)
                          invariant)
                       sections))
           (model (tlaplus-model-create
                   :name (if invariant (format "%s#%s" module invariant) module)
                   :spec spec :config cfg
                   :arguments (tlaplus-ob--arguments params)))
           (checker (tlaplus-ob--symbol params :checker nil)))
      (write-region (concat (tlaplus-cfg-render sections) "\n") nil cfg nil 'silent)
      (let ((tlaplus-tlc-metadir 'temp))
        (let* ((result (tlaplus-tlc-run-sync model checker))
               (output (with-current-buffer " *tlaplus-output*" (buffer-string))))
          (tlaplus-ob--report result output
                              (tlaplus-ob--symbol params :report 'summary)))))))

(defun tlaplus-ob--arguments (params)
  "Return the checker arguments from the :args and :length of PARAMS."
  (append (split-string-and-unquote (or (tlaplus-ob--param params :args) ""))
          (when-let* ((length (tlaplus-ob--param params :length)))
            (list (concat "--length=" length)))))

(defun tlaplus-ob-inductive (body params)
  "Check with Apalache that :invariant of PARAMS is inductive for BODY.
With :safety, also check that it implies that property.  Return one
summary line per check."
  (require 'tlaplus-apalache)
  (let ((invariant (or (tlaplus-ob--param params :invariant)
                       (user-error "Give the inductive invariant with :invariant"))))
    (tlaplus-ob--with-module spec body params
      (let* ((module (file-name-base spec))
             (cfg (concat (file-name-sans-extension spec) ".cfg")))
        (write-region (concat (tlaplus-cfg-render (tlaplus-ob--model-sections params module))
                              "\n")
                      nil cfg nil 'silent)
        (mapconcat
         (lambda (m) (tlaplus-ob--result-line (tlaplus-tlc-run-sync m)))
         (tlaplus-inductive-models
          (tlaplus-model-create :name module :spec spec :config cfg
                                :arguments (tlaplus-ob--arguments params))
          invariant (tlaplus-ob--param params :safety))
         "\n")))))

(defun tlaplus-ob-parse (body params)
  "Parse the module BODY with `tlaplus-parser'; return its errors.
PARAMS are the block's header arguments (:module, :extends, :report)."
  (tlaplus-ob--with-module spec body params
    (let* ((module (file-name-base spec))
           (output (cdr (tlaplus-parser-run-sync (tlaplus-parser-get) spec)))
           ;; Report positions in the block, not in the wrapping module.
           (offset (tlaplus-ob--wrapped-lines body params))
           (diags (mapcar (lambda (d)
                            (if (and (equal (plist-get d :module) module)
                                     (plist-get d :line))
                                (plist-put (copy-sequence d) :line
                                           (- (plist-get d :line) offset))
                              d))
                          (tlaplus-flymake-parse output module))))
      (pcase (tlaplus-ob--symbol params :report 'summary)
        ('table `(("Line" "Column" "Type" "Message") hline
                  ,@(mapcar (lambda (d)
                              (list (or (plist-get d :line) "")
                                    (or (plist-get d :col) "")
                                    (substring (symbol-name (plist-get d :type)) 1)
                                    (plist-get d :message)))
                            diags)))
        ('output (string-trim output))
        (_ (if (null diags)
               (format "%s parses without errors." module)
             (mapconcat (lambda (d)
                          (format "%s:%s:%s: %s: %s" (plist-get d :module)
                                  (or (plist-get d :line) "?") (or (plist-get d :col) "?")
                                  (substring (symbol-name (plist-get d :type)) 1)
                                  (plist-get d :message)))
                        diags "\n")))))))

(defun tlaplus-ob-translate (body params)
  "Return the module BODY with its PlusCal algorithm translated.
PARAMS are the block's header arguments (:module, :extends)."
  (tlaplus-ob--with-module spec body params
    (let* ((dir (file-name-directory spec))
           (cmd (let ((default-directory dir)) (tlaplus-pcal-command spec))))
      (tlaplus--with-temp-buffer
        (setq default-directory dir)
        (let ((code (apply #'process-file (car cmd) nil t nil (cdr cmd))))
          (unless (eql code 0)
            (user-error "PlusCal: %s"
                        (or (car (tlaplus-pcal-parse-error (buffer-string)))
                            (string-trim (buffer-string)))))))
      (with-temp-buffer (insert-file-contents spec) (buffer-string)))))

(defun tlaplus-ob-typeset (body params)
  "Typeset BODY with TLATeX; write :file if given, else return LaTeX.
PARAMS are the block's header arguments (:kind, :file)."
  (let ((kind (tlaplus-ob--symbol params :kind 'tla))
        (file (tlaplus-ob--param params :file)))
    (if file
        (progn (tlaplus-tex-render body file kind) nil)
      (tlaplus-tex-typeset body kind))))

;;;; Babel entry points

;;;###autoload
(defun org-babel-execute:tlaplus (body params)
  "Execute the TLA+ block BODY with header arguments PARAMS.
See the Commentary of ob-tlaplus.el for :action and its arguments."
  (let ((body (org-babel-expand-body:generic body params)))
    (pcase (tlaplus-ob--symbol params :action 'check)
      ('check (tlaplus-ob-check body params))
      ('parse (tlaplus-ob-parse body params))
      ('translate (tlaplus-ob-translate body params))
      ('typeset (tlaplus-ob-typeset body params))
      ('inductive (tlaplus-ob-inductive body params))
      (action (user-error "Unknown :action %s (check, parse, translate, typeset or inductive)"
                          action)))))

;;;###autoload
(defun org-babel-execute:tla (body params)
  "Execute the TLA+ block BODY with PARAMS, as `org-babel-execute:tlaplus'."
  (org-babel-execute:tlaplus body params))

;;;###autoload
(defun org-babel-execute:tlaplus-cfg (body params)
  "Model check with the TLC configuration BODY and PARAMS.
The spec is given with :spec, a named tlaplus block or a .tla file.
Without :spec the block is only a model for others (see :cfg), so
evaluating it, e.g. with `org-babel-execute-buffer', does nothing."
  (if-let* ((spec (tlaplus-ob--param params :spec)))
      (tlaplus-ob-check (tlaplus-ob--block-or-file spec "tlaplus")
                        params
                        (org-babel-expand-body:generic body params))
    (message "tlaplus-cfg block without :spec: nothing to check")
    nil))

(defun org-babel-prep-session:tlaplus (_session _params)
  "Signal that TLA+ blocks have no sessions."
  (user-error "TLA+ blocks do not support sessions"))

;;;; Export

(defun tlaplus-ob-latex-inline-style (text backend _info)
  "Inline TLATeX's style into the LaTeX export TEXT when it is needed.
Added to `org-export-filter-final-output-functions'; BACKEND must
derive from latex and TEXT must use tlatex environments without
loading the style already, so the exported .tex is self-contained."
  (if (and (org-export-derived-backend-p backend 'latex)
           (string-search "\\begin{tlatex}" text)
           (not (string-match-p "\\\\usepackage\\(\\[[^]]*\\]\\)?{tlatex}" text))
           (string-match "^\\\\begin{document}" text))
      (concat (substring text 0 (match-beginning 0))
              "%% TLATeX's style (tlatex.sty), inlined by ob-tlaplus.\n"
              (tlaplus-tex-style-text)
              "\\makeatother\n"
              (substring text (match-beginning 0)))
    text))

(add-hook 'org-export-filter-final-output-functions #'tlaplus-ob-latex-inline-style)

(provide 'ob-tlaplus)
;;; ob-tlaplus.el ends here
