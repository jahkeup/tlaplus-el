;;; tlaplus-apalache.el --- Apalache: symbolic checking and type checking  -*- lexical-binding: t; -*-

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

;; Apalache (https://apalache-mc.org) checks TLA+ symbolically with an
;; SMT solver rather than enumerating states, and type checks specs
;; annotated with "\* @type: ...;" comments (its Snowcat type system).
;; This file makes it available to editors:
;;
;; - The `apalache' checker (registered in tlaplus-backend.el) runs
;;   `apalache-mc check' on any model, bounded by `tlaplus-apalache-length'
;;   steps; `apalache-simulate' runs random symbolic runs.  Passing results
;;   say they are bounded.  Counterexamples, which Apalache writes to files,
;;   are shown in the run buffer.
;; - `tlaplus-apalache-flymake' reports type errors as you edit, next to
;;   SANY's; it only runs on buffers with type annotations.  Enable it with
;;   `tlaplus-apalache-flymake-setup'.
;; - `tlaplus-check-inductive' checks that an invariant is inductive (it
;;   holds initially and is preserved by every step) and, optionally,
;;   that it implies a safety property: TLC cannot do this for large or
;;   unbounded state spaces.
;; - `tlaplus-apalache-typecheck' runs the type checker in a compilation
;;   buffer.
;;
;; Apalache only looks for modules beside the spec, so modules from
;; `tlaplus-library-path' are staged next to it in a temporary directory.

;;; Code:

(require 'tlaplus-core)
(require 'tlaplus-backend)
(require 'tlaplus-tlc)
(require 'tlaplus-cfg-mode)
(require 'tlaplus-mode)
(require 'tlaplus-flymake)
(require 'tlaplus-project)
(require 'flymake)

;;;; Output

(defun tlaplus-apalache-clean-output (output)
  "Return Apalache's OUTPUT without the level and time tags ending its lines."
  (replace-regexp-in-string "[ \t]*[IEWD]@[0-9:.]+$" "" output))

(defun tlaplus-apalache--error-lines (output)
  "Return the lines of OUTPUT that Apalache tagged as errors."
  (let (lines)
    (dolist (line (split-string output "\n"))
      (when (string-match "\\`\\(.*?\\)[ \t]*E@[0-9:.]+\\'" line)
        (push (match-string 1 line) lines)))
    (nreverse lines)))

;;;; Staging modules

(defun tlaplus-apalache--stage (spec dirs stage)
  "Link SPEC and the modules of its directory and DIRS into STAGE.
Return the staged spec.  Modules found first win: SPEC's directory,
then DIRS in order."
  (make-directory stage t)
  (dolist (dir (cons (file-name-directory (expand-file-name spec)) dirs))
    (dolist (file (and (file-directory-p dir) (directory-files dir t "\\.tla\\'")))
      (let ((link (expand-file-name (file-name-nondirectory file) stage)))
        (unless (file-exists-p link)
          (make-symbolic-link (file-local-name file) link)))))
  (expand-file-name (file-name-nondirectory spec) stage))

;;;; Invocations

(defun tlaplus-apalache--invocation (subcommand spec keys)
  "Return the arguments running Apalache's SUBCOMMAND on SPEC.
KEYS are those of `tlaplus-checker-invocation'."
  (let* ((defaults (plist-get keys :defaults))
         (dir (or (plist-get keys :directory) default-directory))
         (metadir (plist-get keys :metadir))
         (config (plist-get keys :config))
         (stage-dirs (plist-get (plist-get keys :library) :stage))
         (spec (if (and stage-dirs metadir)
                   (file-local-name
                    (tlaplus-apalache--stage (expand-file-name spec dir) stage-dirs
                                             (expand-file-name "modules" metadir)))
                 spec)))
    (append (list subcommand)
            (unless (member "--length" (tlaplus--option-names defaults))
              (list (format "--length=%d" tlaplus-apalache-length)))
            defaults
            (and config (list (concat "--config=" config)))
            (and metadir (list (concat "--out-dir="
                                       (file-local-name (expand-file-name "out" metadir)))))
            (list spec))))

;;;###autoload
(defun tlaplus-apalache-check-invocation (spec &rest keys)
  "Return the `apalache-mc check' arguments for SPEC; see KEYS."
  (tlaplus-apalache--invocation "check" spec keys))

;;;###autoload
(defun tlaplus-apalache-simulate-invocation (spec &rest keys)
  "Return the `apalache-mc simulate' arguments for SPEC; see KEYS."
  (tlaplus-apalache--invocation "simulate" spec keys))

;;;; Results

(defun tlaplus-apalache--condition-owners (output)
  "Return, for each verification condition in OUTPUT, its invariant's name.
Apalache numbers the conditions it checks, splitting an invariant
that is a conjunction into several, so \"state invariant 3\" is the
fourth condition, not necessarily the fourth invariant."
  (let ((owners nil) (current nil))
    (dolist (line (split-string output "\n"))
      (cond
       ((string-match "verification conditions from the invariant \\([A-Za-z0-9_]+\\)" line)
        (setq current (match-string 1 line)))
       ((and current (string-match "VCGen produced \\([0-9]+\\) verification" line))
        (dotimes (_ (string-to-number (match-string 1 line)))
          (push current owners))
        (setq current nil))))
    (nreverse owners)))

;;;###autoload
(defun tlaplus-apalache-classify (output exit-code &optional _command-p)
  "Classify Apalache OUTPUT ending with EXIT-CODE, like `tlaplus-tlc-classify'.
Exit 0 is a pass that holds only up to the bound, 12 a violation, and
anything else (120 type errors, 255 input errors, ...) an error."
  (let* ((clean (tlaplus-apalache-clean-output output))
         (length (and (string-match
                       "Checker reports no error up to computation length \\([0-9]+\\)"
                       clean)
                      (match-string 1 clean)))
         (invariants (tlaplus-apalache--condition-owners clean))
         (status (pcase exit-code
                   (0 'pass)
                   (12 'fail)
                   (_ 'error)))
         (message
          (pcase status
            ('pass (format "no error up to length %s (bounded)" (or length "?")))
            ('fail
             (cond
              ((string-match "State \\([0-9]+\\): state invariant \\([0-9]+\\) violated"
                             clean)
               (let ((state (match-string 1 clean))
                     (index (string-to-number (match-string 2 clean))))
                 (format "Invariant %s is violated in state %s."
                         (or (nth index invariants) (format "#%d" index)) state)))
              ((string-search "Found a deadlock" clean) "Deadlock reached.")
              (t (or (car (tlaplus-apalache--error-lines output))
                     "Apalache found an error."))))
            (_ (or (car (tlaplus-apalache--error-lines output))
                   (format "apalache-mc exited with status %s" exit-code))))))
    (list :status status :message message :states nil :distinct nil)))

;;;###autoload
(defun tlaplus-apalache-report (output _rundir)
  "Return the counterexample Apalache wrote for OUTPUT, or nil."
  (when (string-match "Check the trace in: \\([^,\n]+\\.tla\\)" output)
    (let ((file (string-trim (match-string 1 output))))
      (when (file-readable-p file)
        (concat "Counterexample (" (file-name-nondirectory file) "):\n"
                (with-temp-buffer (insert-file-contents file) (buffer-string)))))))

;;;; Type checking

(defun tlaplus-apalache-parse-typecheck (output module source)
  "Parse `apalache-mc typecheck' OUTPUT for MODULE into diagnostic plists.
SOURCE is the buffer holding MODULE, used to place errors that come
without a location (missing annotations).  The plists are as for
`tlaplus-flymake-parse'.  Parse errors are left to the parser."
  (let ((file (concat module ".tla")) diags)
    (dolist (line (tlaplus-apalache--error-lines output))
      (cond
       ((string-match (rx bos "[" (group (+ (not (in "]:")))) ":" (group (+ digit)) ":"
                          (group (+ digit)) "-" (group (+ digit)) ":" (group (+ digit))
                          "]: " (group (+ anything)))
                      line)
        (when (equal (match-string 1 line) file)
          (push (list :type :error :module module
                      :line (string-to-number (match-string 2 line))
                      :col (string-to-number (match-string 3 line))
                      :end-line (string-to-number (match-string 4 line))
                      :end-col (string-to-number (match-string 5 line))
                      :message (match-string 6 line))
                diags)))
       ((string-match "Expected a type annotation for \\(?:VARIABLE\\|CONSTANT\\) \\([A-Za-z0-9_]+\\)"
                      line)
        (let* ((name (match-string 1 line))
               (pos (with-current-buffer source
                      (nth 1 (assoc name (tlaplus-definitions))))))
          (push (list :type :error :module module :line nil :pos pos :name name
                      :message (replace-regexp-in-string "\\`Typing input error: " "" line))
                diags)))))
    (nreverse diags)))

(defvar-local tlaplus-apalache--flymake-process nil
  "The Apalache process of the running type check.")

(defun tlaplus-apalache--annotated-p ()
  "Return non-nil if the buffer has Apalache type annotations."
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (re-search-forward "@type\\(?:Alias\\)?:" nil t))))

;;;###autoload
(defun tlaplus-apalache-flymake (report-fn &rest _args)
  "Flymake backend reporting Apalache type errors to REPORT-FN.
Buffers without type annotations are not checked."
  (when (process-live-p tlaplus-apalache--flymake-process)
    (kill-process tlaplus-apalache--flymake-process))
  (if (not (tlaplus-apalache--annotated-p))
      (funcall report-fn nil)
    (let* ((source (current-buffer))
           (module (or (tlaplus-module-name) "Spec"))
           (origin (and buffer-file-name (file-name-directory buffer-file-name)))
           (cmd (tlaplus-tool-command 'apalache "typecheck"))
           (tmpdir (make-nearby-temp-file "tlaplus-apalache-" t))
           (stage (expand-file-name "modules" tmpdir))
           (file (expand-file-name (concat module ".tla") stage))
           (default-directory (file-name-as-directory tmpdir)))
      (condition-case err
          (progn
            (make-directory stage t)
            (save-restriction
              (widen)
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region nil nil file nil 'silent)))
            ;; The buffer's siblings and library modules, beside the copy.
            (when origin
              (tlaplus-apalache--stage (expand-file-name (concat module ".tla") origin)
                                       (tlaplus--library-directories origin)
                                       stage))
            (setq tlaplus-apalache--flymake-process
                  (make-process
                   :name "tlaplus-apalache-flymake"
                   :noquery t
                   :connection-type 'pipe
                   :file-handler t
                   :buffer (generate-new-buffer " *tlaplus-apalache-flymake*")
                   :command (append cmd
                                    (list (concat "--out-dir="
                                                  (file-local-name
                                                   (expand-file-name "out" tmpdir)))
                                          (file-local-name file)))
                   :sentinel
                   (lambda (proc _event)
                     (when (memq (process-status proc) '(exit signal))
                       (unwind-protect
                           (when (and (buffer-live-p source)
                                      (eq proc (buffer-local-value
                                                'tlaplus-apalache--flymake-process
                                                source)))
                             (let ((output (with-current-buffer (process-buffer proc)
                                             (buffer-string))))
                               (funcall report-fn
                                        (tlaplus-apalache--diagnostics
                                         source
                                         (tlaplus-apalache-parse-typecheck
                                          output module source)))))
                         (kill-buffer (process-buffer proc))
                         (delete-directory tmpdir t)))))))
        (error
         (ignore-errors (delete-directory tmpdir t))
         (signal (car err) (cdr err)))))))

(defun tlaplus-apalache--diagnostics (source diags)
  "Convert type checking DIAGS into Flymake diagnostics in SOURCE."
  (with-current-buffer source
    (mapcar
     (lambda (d)
       (let ((r (cond
                 ((plist-get d :line)
                  (tlaplus-flymake--region (plist-get d :line) (plist-get d :col)
                                           (plist-get d :end-line) (plist-get d :end-col)))
                 ((plist-get d :pos)
                  (cons (plist-get d :pos)
                        (+ (plist-get d :pos) (length (plist-get d :name)))))
                 (t (flymake-diag-region source 1)))))
         (flymake-make-diagnostic source (car r) (cdr r) :error
                                  (concat "Apalache: " (plist-get d :message)))))
     diags)))

;;;###autoload
(defun tlaplus-apalache-flymake-setup ()
  "Add Apalache's type checking to Flymake in this buffer, next to SANY."
  (add-hook 'flymake-diagnostic-functions #'tlaplus-apalache-flymake nil t)
  (flymake-mode 1))

;;;###autoload
(defun tlaplus-apalache-typecheck (&optional file)
  "Type check FILE (default: the current buffer's) with Apalache via `compile'."
  (interactive)
  (let ((file (expand-file-name
               (or file buffer-file-name (user-error "Buffer is not visiting a file")))))
    (when (and (called-interactively-p 'any) (buffer-modified-p)
               (equal file buffer-file-name))
      (save-buffer))
    (let* ((dir (file-name-directory file))
           (tmpdir (make-nearby-temp-file "tlaplus-apalache-" t))
           (staged (tlaplus-apalache--stage file (tlaplus--library-directories dir)
                                            (expand-file-name "modules" tmpdir)))
           (default-directory dir)
           ;; This buffer's environment, which may be buffer-local.
           (compilation-environment process-environment)
           (compilation-buffer-name-function (lambda (_) "*tlaplus-apalache*")))
      (compilation-start
       (concat
        ;; Locations name the file only; resolve them beside the original.
        (format "echo %s; " (shell-quote-argument
                             (format "tlaplus: Entering directory '%s'" dir)))
        (combine-and-quote-strings
         (tlaplus-tool-command 'apalache "typecheck"
                               (concat "--out-dir=" (file-local-name
                                                     (expand-file-name "out" tmpdir)))
                               (file-local-name staged))))
       #'tlaplus-tlc-mode))))

;;;; Inductive invariants

(defun tlaplus-apalache--spec-init-next (spec name)
  "Return (INIT . NEXT) from the definition of NAME in the file SPEC.
NAME is a temporal formula such as Init /\\ [][Next]_vars."
  (with-temp-buffer
    (insert-file-contents spec)
    (set-syntax-table tlaplus-mode-syntax-table)
    (setq-local syntax-propertize-function #'tlaplus-syntax-propertize)
    (let* ((defs (tlaplus-definitions))
           (def (assoc name defs))
           (end (or (cl-loop for d in defs when (> (nth 1 d) (nth 1 (or def '(nil 0))))
                             minimize (nth 1 d))
                    (point-max)))
           (body (and def (buffer-substring-no-properties (nth 1 def) end)))
           (case-fold-search nil))
      (if (and body
               (string-match "==[ \t\n]*\\(?:/\\\\[ \t\n]*\\)?\\([A-Za-z0-9_]+\\)" body))
          (let ((init (match-string 1 body)))
            (if (string-match "\\[\\][ \t\n]*\\[[ \t\n]*\\([A-Za-z0-9_]+\\)[ \t\n]*\\]_" body)
                (cons init (match-string 1 body))
              (user-error "Cannot find the next-state action of %s; use INIT and NEXT in the model"
                          name)))
        (user-error "Cannot find the initial predicate of %s; use INIT and NEXT in the model"
                    name)))))

(defun tlaplus-apalache--plain-config (model)
  "Return a configuration file for MODEL with INIT/NEXT and no invariants.
Apalache's --init only takes effect with INIT/NEXT, so a SPECIFICATION
is replaced by the initial predicate and next-state action it names.
The file is written under a stable name in the variable
`temporary-file-directory', so re-runs work."
  (let* ((cfg (or (tlaplus-model-config model)
                  (user-error "Model %s has no configuration"
                              (tlaplus-model-display-name model))))
         (sections (tlaplus-cfg-sections cfg))
         (spec-name (car (tlaplus-cfg-names sections 'specification)))
         (init-next (and spec-name
                         (tlaplus-apalache--spec-init-next (tlaplus-model-spec model)
                                                           spec-name)))
         (sections (append
                    (seq-remove (lambda (s) (memq (car s) '(invariants properties
                                                            specification)))
                                sections)
                    (and init-next
                         (list (list 'init "INIT" (car init-next))
                               (list 'next "NEXT" (cdr init-next))))))
         (file (expand-file-name
                (format "tlaplus-%s-plain.cfg" (substring (md5 cfg) 0 12))
                temporary-file-directory)))
    (with-temp-file file
      (insert "\\* Generated by tlaplus.el from " cfg "\n"
              (tlaplus-cfg-render sections) "\n"))
    file))

(defun tlaplus-inductive-models (model invariant &optional safety)
  "Return the Apalache models showing INVARIANT is inductive for MODEL.
They check that INVARIANT holds initially, that every step preserves
it and, with SAFETY, that INVARIANT implies SAFETY."
  (let* ((cfg (tlaplus-apalache--plain-config model))
         (name (tlaplus-model-display-name model))
         (make (lambda (label args)
                 (tlaplus-model-create :name (format "%s: %s" name label)
                                       :spec (tlaplus-model-spec model)
                                       :config cfg
                                       :arguments (append (tlaplus-model-arguments model)
                                                          args)
                                       :checker 'apalache))))
    (delq nil
          (list (funcall make (format "Init => %s" invariant)
                         (list (concat "--inv=" invariant) "--length=0"))
                (funcall make (format "%s /\\ Next => %s'" invariant invariant)
                         (list (concat "--init=" invariant)
                               (concat "--inv=" invariant) "--length=1"))
                (and safety
                     (funcall make (format "%s => %s" invariant safety)
                              (list (concat "--init=" invariant)
                                    (concat "--inv=" safety) "--length=0")))))))

;;;###autoload
(defun tlaplus-check-inductive (model invariant &optional safety)
  "Check with Apalache that INVARIANT is an inductive invariant of MODEL.
Three checks: INVARIANT holds in every initial state, it is preserved
by every step from any state satisfying it, and (when SAFETY, an
invariant or property name, is given) it implies SAFETY.  Unlike model
checking, this covers unbounded state spaces.  Apalache starts from
INVARIANT as an initial predicate, so it must constrain every variable
\(conjoin TypeOK).  Interactively, MODEL is one of the models for the
current buffer."
  (interactive
   (let* ((models (or (car (tlaplus-models-for-buffer))
                      (user-error "No TLA+ models found")))
          (model (if (cdr models) (tlaplus--read-model "Model: " models) (car models)))
          (candidates (tlaplus--assertion-candidates model))
          (default (tlaplus--symbol-at-point))
          (invariant (completing-read (format-prompt "Inductive invariant" default)
                                      candidates nil nil nil 'tlaplus-assertion-history
                                      default))
          (safety (completing-read "Implies safety property (empty for none): "
                                   candidates nil nil nil 'tlaplus-assertion-history)))
     (list model invariant (and (not (string-empty-p safety)) safety))))
  (tlaplus--save-specs)
  (tlaplus-tlc-run (tlaplus-inductive-models model invariant safety)
                   :title (format "Inductive invariant %s" invariant)))

(provide 'tlaplus-apalache)
;;; tlaplus-apalache.el ends here
