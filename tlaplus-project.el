;;; tlaplus-project.el --- TLA+ models alongside an implementation  -*- lexical-binding: t; -*-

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

;; Treat a project's TLC models as a test suite that can be run from
;; any buffer, including the implementation the specs describe.
;;
;; The suite is `tlaplus-models' when set (typically in .dir-locals.el)
;; and otherwise every TLC model found by `project-files' (a .cfg file
;; whose spec can be determined, see `tlaplus-cfg-spec-file').
;;
;; Buffers can be "wired up" to the models that matter for them, either
;; with `tlaplus-associated-models' or with annotations in comments:
;;
;;   // tlaplus-model: specs/Raft.cfg
;;   // tlaplus-model: specs/Raft.cfg#LeaderCompleteness
;;
;; The second form checks just one invariant or property of the model,
;; an "assertion".  `tlaplus-test-dwim' runs the wired-up models, or
;; those of the spec or model being edited, and falls back to the whole
;; suite.  `tlaplus-dev-mode' gives implementation buffers the same
;; commands under `tlaplus-dev-mode-prefix'.

;;; Code:

(require 'tlaplus-core)
(require 'tlaplus-tlc)
(require 'tlaplus-cfg-mode)
(require 'tlaplus-mode)
(require 'project)

(defun tlaplus--model-entry-safe-p (entry)
  "Return non-nil if model ENTRY is safe as a file-local value.
Entries running commands or passing TLC arguments (which can write
arbitrary files, e.g. -dump) are never considered safe."
  (or (stringp entry)
      (and (plistp entry)
           (cl-loop for (k v) on entry by #'cddr
                    always (pcase k
                             ((or :name :spec :config) (stringp v))
                             ;; Only checkers the user has registered.
                             (:checker (tlaplus--registered-checker-p v))
                             (_ nil))))))

(defun tlaplus--model-entries-safe-p (value)
  "Return non-nil if VALUE is a safe list of model entries."
  (and (listp value) (cl-every #'tlaplus--model-entry-safe-p value)))

(defcustom tlaplus-models nil
  "The project's TLA+ model suite, or nil to discover it.
Each entry is a path (relative to the project root) to a TLC .cfg
file or a .tla spec, or a plist with any of:

  :name       label used in summaries and for references
  :spec       the .tla file
  :config     the TLC .cfg file
  :args       extra TLC arguments (list of strings)
  :command    a shell command run instead of TLC, judged by exit status
  :directory  where :command runs (default: the project root)

Set it in .dir-locals.el, for example:

  ((nil . ((tlaplus-models . (\"specs/MC.cfg\"
                              (:name \"liveness\" :spec \"specs/MC.tla\"
                               :config \"specs/Live.cfg\"))))))"
  :group 'tlaplus
  :type '(repeat (choice file plist))
  :safe #'tlaplus--model-entries-safe-p)

(defcustom tlaplus-associated-models nil
  "Models to check from the current buffer, for `tlaplus-test-dwim'.
Entries are as in `tlaplus-models', or the :name of one of them.  A
path may end in #NAME to check only invariant or property NAME.
Usually set per directory or file to wire implementation code to the
models of its specification."
  :group 'tlaplus
  :type '(repeat (choice string plist))
  :safe #'tlaplus--model-entries-safe-p)

(defconst tlaplus--annotation-re
  "tlaplus-model:[ \t]*\\([^ \t\n*]+\\)"
  "Regexp matching a model annotation in a comment.")

;;;; Building models

(defun tlaplus--split-assertion (path)
  "Split PATH of the form FILE#NAME into (FILE . NAME)."
  (if (string-match "\\`\\(.*\\)#\\([A-Za-z0-9_]+\\)\\'" path)
      (cons (match-string 1 path) (match-string 2 path))
    (cons path nil)))

(defun tlaplus--model-from-file (file root &optional name)
  "Return a `tlaplus-model' for FILE (a .cfg or .tla) or nil.
NAME defaults to FILE relative to ROOT, without its extension."
  (let* ((file (expand-file-name file root))
         (name (or name (file-name-sans-extension (file-relative-name file root)))))
    (cond
     ((not (file-exists-p file)) nil)
     ((string-suffix-p ".cfg" file)
      (when-let* ((spec (tlaplus-cfg-spec-file file)))
        (tlaplus-model-create :name name :spec spec :config file)))
     ((string-suffix-p ".tla" file)
      (let ((cfg (concat (file-name-sans-extension file) ".cfg")))
        (tlaplus-model-create :name name :spec file
                              :config (and (file-exists-p cfg) cfg)))))))

(defun tlaplus--model-from-plist (plist root)
  "Return a `tlaplus-model' described by PLIST relative to ROOT."
  (let* ((spec (plist-get plist :spec))
         (config (plist-get plist :config))
         (spec (cond (spec (expand-file-name spec root))
                     (config (tlaplus-cfg-spec-file (expand-file-name config root))))))
    (tlaplus-model-create
     :name (or (plist-get plist :name)
               (and (or config spec)
                    (file-name-sans-extension
                     (file-relative-name (or config spec) root))))
     :spec spec
     :config (and config (expand-file-name config root))
     :arguments (plist-get plist :args)
     :checker (plist-get plist :checker)
     :command (plist-get plist :command)
     :directory (and (plist-get plist :command)
                     (expand-file-name (or (plist-get plist :directory) ".") root)))))

(defun tlaplus-discover-models (&optional root)
  "Return the TLC models found under ROOT (default: the project root).
Uses `project-files', so ignored files are skipped."
  (let* ((root (file-name-as-directory (or root (tlaplus-project-root))))
         (project (project-current nil root))
         (files (if project
                    (project-files project (list root))
                  (directory-files-recursively root "\\.cfg\\'"))))
    (delq nil
          (mapcar (lambda (f)
                    (and (string-suffix-p ".cfg" f)
                         (not (string-match-p "_TTrace_\\|/states/" f))
                         (tlaplus--model-from-file f root)))
                  (sort (seq-filter (lambda (f) (string-suffix-p ".cfg" f)) files)
                        #'string<)))))

(defun tlaplus-project-models (&optional root)
  "Return the suite of models for the project at ROOT."
  (let ((root (file-name-as-directory (or root (tlaplus-project-root)))))
    (if tlaplus-models
        (delq nil (mapcar (lambda (e) (tlaplus--resolve-entry e root nil)) tlaplus-models))
      (tlaplus-discover-models root))))

(defun tlaplus--assertion-model (model assertion)
  "Return a copy of MODEL checking only ASSERTION, a cfg name.
The kind (invariant or property) is taken from MODEL's configuration
and defaults to invariant.  The derived configuration is written to
the variable `temporary-file-directory' under a stable name, so re-runs work."
  (let* ((cfg (tlaplus-model-config model))
         (sections (if cfg (tlaplus-cfg-sections cfg)
                     (user-error "Model %s has no configuration"
                                 (tlaplus-model-display-name model))))
         (kind (or (car (rassoc assertion (tlaplus-cfg-assertions cfg)))
                   'invariant))
         (tmp (expand-file-name
               (format "tlaplus-%s-%s.cfg" (substring (md5 cfg) 0 12) assertion)
               temporary-file-directory)))
    (with-temp-file tmp
      (insert "\\* Generated by tlaplus.el from " cfg "\n"
              (tlaplus-cfg-render (tlaplus-cfg-with-assertion sections kind assertion))
              "\n"))
    (tlaplus-model-create :name (format "%s#%s" (tlaplus-model-display-name model)
                                        assertion)
                          :spec (tlaplus-model-spec model)
                          :config tmp
                          :arguments (tlaplus-model-arguments model)
                          :checker (tlaplus-model-checker model))))

(defun tlaplus--resolve-entry (entry root base &optional by-name)
  "Resolve model ENTRY into a `tlaplus-model', or nil.
ENTRY is a plist or a path, optionally ending in #ASSERTION.  Paths are
tried relative to BASE (when non-nil) and then ROOT.  With BY-NAME, a
string that is not a file may also name a model of the project suite."
  (if (consp entry)
      (tlaplus--model-from-plist entry root)
    (pcase-let* ((`(,path . ,assertion) (tlaplus--split-assertion entry))
                 (file (seq-find #'file-exists-p
                                 (delq nil (list (and base (expand-file-name path base))
                                                 (expand-file-name path root)))))
                 (model (cond (file (tlaplus--model-from-file file root))
                              (by-name
                               (seq-find (lambda (m) (equal (tlaplus-model-name m) path))
                                         (tlaplus-project-models root))))))
      (cond ((null model)
             (message "tlaplus: no model %S" entry)
             nil)
            (assertion (tlaplus--assertion-model model assertion))
            (t model)))))

;;;; What to run from the current buffer

(defun tlaplus-buffer-annotations ()
  "Return the model references in `tlaplus-model:' annotations."
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (let (refs)
        (while (re-search-forward tlaplus--annotation-re nil t)
          (push (match-string-no-properties 1) refs))
        (nreverse refs)))))

(defun tlaplus-associated (&optional root)
  "Return the models explicitly wired to the current buffer.
These come from `tlaplus-associated-models' and annotations.  ROOT
defaults to the project root."
  (let ((root (file-name-as-directory (or root (tlaplus-project-root))))
        (base (and buffer-file-name (file-name-directory buffer-file-name))))
    (delq nil (mapcar (lambda (e) (tlaplus--resolve-entry e root base t))
                      (append tlaplus-associated-models
                              (tlaplus-buffer-annotations))))))

(defun tlaplus--spec-models (spec models)
  "Return the MODELS checking SPEC, directly or through a module using it."
  (let* ((spec (expand-file-name spec))
         (module (file-name-base spec))
         (direct (seq-filter (lambda (m) (equal (tlaplus-model-spec m) spec)) models)))
    (or direct
        (seq-filter
         (lambda (m)
           (when-let* ((other (tlaplus-model-spec m)))
             (with-temp-buffer
               (insert-file-contents other)
               (let ((case-fold-search nil))
                 (re-search-forward
                  (concat "\\_<\\(?:EXTENDS\\|INSTANCE\\)\\_>[^=]*?\\_<"
                          (regexp-quote module) "\\_>")
                  nil t)))))
         models))))

(defun tlaplus-models-for-buffer ()
  "Return (MODELS . DESCRIPTION) for what the current buffer should check.
In order: models wired to the buffer, the model being edited, models
of the spec being edited, and finally the whole project suite."
  (let ((root (tlaplus-project-root)))
    (or (when-let* ((assoc (tlaplus-associated root)))
          (cons assoc "associated models"))
        (when (and buffer-file-name (derived-mode-p 'tlaplus-cfg-mode))
          (when-let* ((m (tlaplus--model-from-file buffer-file-name root)))
            (cons (list m) (tlaplus-model-display-name m))))
        (when (and buffer-file-name (string-suffix-p ".tla" buffer-file-name))
          (let ((models (tlaplus--spec-models
                         buffer-file-name
                         (append (tlaplus-project-models root)
                                 (let ((m (tlaplus--model-from-file
                                           buffer-file-name root)))
                                   (and m (tlaplus-model-config m) (list m)))))))
            (when models
              (cons (seq-uniq models (lambda (a b)
                                       (equal (tlaplus-model-config a)
                                              (tlaplus-model-config b))))
                    (format "models of %s" (file-name-base buffer-file-name))))))
        (cons (tlaplus-project-models root) "TLA+ suite"))))

;;;; Commands

(defun tlaplus--save-specs ()
  "Offer to save modified TLA+ buffers, like `compile' does."
  (save-some-buffers (not compilation-ask-about-save)
                     (lambda ()
                       (and buffer-file-name
                            (string-match-p "\\.\\(tla\\|cfg\\)\\'" buffer-file-name)))))

;;;###autoload
(defun tlaplus-read-checker (&optional prompt)
  "Read the name of a registered model checker with PROMPT."
  (intern (completing-read (format-prompt (or prompt "Model checker")
                                          tlaplus-checker)
                           (mapcar #'symbol-name (tlaplus-checker-names))
                           nil t nil 'tlaplus-checker-history
                           (symbol-name tlaplus-checker))))

(defun tlaplus--checker-arg (arg)
  "Return the checker chosen with prefix ARG, or nil for the default."
  (and arg (tlaplus-read-checker)))

(defun tlaplus--checker-title (title checker)
  "Return TITLE, mentioning CHECKER when one was chosen."
  (if checker (format "%s [%s]" title checker) title))

;;;###autoload
(defun tlaplus-test-dwim (&optional checker)
  "Check the TLA+ models relevant to the current buffer.
Runs the models wired to the buffer (`tlaplus-associated-models' or
`tlaplus-model:' annotations), else the model or spec being edited,
else the whole project suite.  With a prefix argument, read the
CHECKER to use instead of `tlaplus-checker'."
  (interactive (list (tlaplus--checker-arg current-prefix-arg)))
  (tlaplus--save-specs)
  (pcase-let ((`(,models . ,title) (tlaplus-models-for-buffer)))
    (unless models (user-error "No TLA+ models found in %s" (tlaplus-project-root)))
    (tlaplus-tlc-run models :title (tlaplus--checker-title title checker)
                     :checker checker)))

;;;###autoload
(defun tlaplus-run-suite (&optional checker)
  "Check every model of the project's TLA+ suite.
With a prefix argument, read the CHECKER to use."
  (interactive (list (tlaplus--checker-arg current-prefix-arg)))
  (tlaplus--save-specs)
  (let ((models (tlaplus-project-models)))
    (unless models (user-error "No TLA+ models found in %s" (tlaplus-project-root)))
    (tlaplus-tlc-run models :title (tlaplus--checker-title "TLA+ suite" checker)
                     :checker checker)))

(defun tlaplus--read-model (prompt models)
  "Read one of MODELS with PROMPT."
  (let* ((table (mapcar (lambda (m) (cons (tlaplus-model-display-name m) m)) models))
         (choice (completing-read prompt table nil t nil 'tlaplus-model-history)))
    (cdr (assoc choice table))))

;;;###autoload
(defun tlaplus-run-model (model &optional checker)
  "Check MODEL, read from the project suite.
With a prefix argument, read the CHECKER to use."
  (interactive
   (list (tlaplus--read-model "Run TLA+ model: "
                              (or (tlaplus-project-models)
                                  (user-error "No TLA+ models found")))
         (tlaplus--checker-arg current-prefix-arg)))
  (tlaplus--save-specs)
  (tlaplus-tlc-run (list model)
                   :title (tlaplus--checker-title (tlaplus-model-display-name model)
                                                  checker)
                   :checker checker))

(defun tlaplus--assertion-candidates (model)
  "Return assertion names for MODEL: its cfg's, then the spec's operators."
  (let ((declared (and (tlaplus-model-config model)
                       (mapcar #'cdr (tlaplus-cfg-assertions (tlaplus-model-config model)))))
        (defs (and (tlaplus-model-spec model)
                   (mapcar #'car (seq-filter (lambda (d) (eq (nth 2 d) 'operator))
                                             (tlaplus--definitions-in-file
                                              (tlaplus-model-spec model)))))))
    (delete-dups (append declared defs))))

;;;###autoload
(defun tlaplus-check-assertion (model assertion &optional checker)
  "Check only ASSERTION (an invariant or property) of MODEL.
Interactively, MODEL is chosen among the models for the current
buffer and ASSERTION among the invariants and properties of its
configuration or any operator of its spec.  Other assertions of the
model are not checked.  With a prefix argument, read the CHECKER."
  (interactive
   (let* ((models (or (car (tlaplus-models-for-buffer))
                      (user-error "No TLA+ models found")))
          (model (if (cdr models)
                     (tlaplus--read-model "Model: " models)
                   (car models)))
          (default (tlaplus--symbol-at-point)))
     (list model
           (completing-read (format-prompt "Check assertion" default)
                            (tlaplus--assertion-candidates model)
                            nil nil nil 'tlaplus-assertion-history default)
           (tlaplus--checker-arg current-prefix-arg))))
  (tlaplus--save-specs)
  (let ((m (tlaplus--assertion-model model assertion)))
    (tlaplus-tlc-run (list m)
                     :title (tlaplus--checker-title (tlaplus-model-display-name m)
                                                    checker)
                     :checker checker)))

;;;###autoload
(defun tlaplus-rerun ()
  "Re-run the last TLA+ check."
  (interactive)
  (tlaplus-tlc-rerun))

;;;; Minor mode for implementation buffers

(defvar tlaplus-dev-mode-map (make-sparse-keymap)
  "Keymap for `tlaplus-dev-mode'.")

(defun tlaplus--dev-mode-set-prefix (symbol value)
  "Set SYMBOL to VALUE and bind that prefix in `tlaplus-dev-mode-map'."
  (set-default-toplevel-value symbol value)
  (setcdr tlaplus-dev-mode-map nil)
  (when value
    (define-key tlaplus-dev-mode-map (kbd value) 'tlaplus-command-map)))

(defcustom tlaplus-dev-mode-prefix "C-c +"
  "Key prefix for `tlaplus-command-map' in `tlaplus-dev-mode'."
  :group 'tlaplus
  :type '(choice (const :tag "None" nil) key)
  :set #'tlaplus--dev-mode-set-prefix)

;;;###autoload
(define-minor-mode tlaplus-dev-mode
  "Run TLA+ models from implementation buffers.

With this mode, `tlaplus-dev-mode-prefix' gives access to
`tlaplus-command-map':

\\{tlaplus-command-map}"
  :lighter " TLA+"
  :group 'tlaplus
  :keymap tlaplus-dev-mode-map)

;;;###autoload
(defun tlaplus-dev-mode-maybe ()
  "Enable `tlaplus-dev-mode' when the buffer is wired to TLA+ models.
Suitable for `hack-local-variables-hook', so directory-local
`tlaplus-associated-models' are taken into account."
  (when (and (not (derived-mode-p 'tlaplus-mode 'tlaplus-cfg-mode))
             (or tlaplus-associated-models
                 (save-excursion
                   (save-restriction
                     (widen)
                     (goto-char (point-min))
                     (re-search-forward tlaplus--annotation-re nil t)))))
    (tlaplus-dev-mode 1)))

(provide 'tlaplus-project)
;;; tlaplus-project.el ends here
