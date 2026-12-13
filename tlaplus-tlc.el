;;; tlaplus-tlc.el --- Run TLC, SANY and the REPL from Emacs  -*- lexical-binding: t; -*-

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

;; Running the TLA+ tools:
;;
;; - `tlaplus-model' describes something to check: a spec plus a TLC
;;   configuration, or an arbitrary command (for example an
;;   implementation test producing traces that TLC validates).
;; - `tlaplus-tlc-run' runs a list of models one after another in a
;;   `tlaplus-tlc-mode' buffer (a `compilation-mode' derivative, so
;;   `next-error' visits TLC and SANY source locations and the states of
;;   error traces) and finishes with a PASS/FAIL summary.  Results are
;;   passed to `tlaplus-run-finished-functions'.
;; - `tlaplus-tlc-run-sync' runs one model synchronously and returns a
;;   `tlaplus-result' (used by the ERT bridge).
;; - `tlaplus-sany-check' parses the current module with SANY through
;;   `compile', and `tlaplus-repl' starts the TLA+ REPL under comint.

;;; Code:

(require 'tlaplus-core)
(require 'tlaplus-backend)
(require 'compile)
(require 'comint)
(require 'subr-x)

(defcustom tlaplus-tlc-metadir 'temp
  "Where TLC writes its states directory.
`temp' uses a fresh temporary directory per run (removed afterwards),
nil lets TLC create states/ next to the spec, and a string names a
directory (relative to the spec)."
  :group 'tlaplus
  :type '(choice (const :tag "Temporary directory" temp)
                 (const :tag "TLC default (states/)" nil)
                 directory)
  :safe (lambda (v) (memq v '(nil temp))))

(defcustom tlaplus-run-finished-functions nil
  "Functions called with the list of `tlaplus-result's after a run."
  :group 'tlaplus
  :type 'hook)

(defcustom tlaplus-tlc-buffer-name "*tlaplus*"
  "Name of the buffer showing model checking runs."
  :group 'tlaplus
  :type 'string)

(defface tlaplus-pass-face '((t :inherit success))
  "Face for passing models in run summaries."
  :group 'tlaplus)

(defface tlaplus-fail-face '((t :inherit error))
  "Face for failing models in run summaries."
  :group 'tlaplus)

;;;; Models and results

(cl-defstruct (tlaplus-model (:constructor tlaplus-model-create)
                             (:copier nil))
  "Something to check with a model checker.
NAME labels it in summaries.  SPEC is the .tla file and CONFIG the TLC
configuration (nil to let the checker use SPEC's .cfg).  ARGUMENTS are
extra checker arguments.  CHECKER names the checker to use (see
`tlaplus-checkers'), nil for the run's or `tlaplus-checker'.  When
COMMAND (a shell command string) is non-nil it is run instead, in
DIRECTORY, and judged by its exit status."
  name spec config arguments command directory checker)

(cl-defstruct (tlaplus-result (:constructor tlaplus-result-create)
                              (:copier nil))
  "Outcome of checking a `tlaplus-model'.
STATUS is `pass', `fail' (a property, assertion or deadlock
violation) or `error' (the model could not be checked).  MESSAGE
summarises the first error.  STATES and DISTINCT are state counts."
  model status exit-code message states distinct)

(defun tlaplus-model-display-name (model)
  "Return a short label for MODEL."
  (or (tlaplus-model-name model)
      (when-let* ((f (or (tlaplus-model-config model) (tlaplus-model-spec model))))
        (file-name-base f))
      (tlaplus-model-command model)
      "model"))

(defun tlaplus-model-default-directory (model)
  "Return the directory in which to run MODEL."
  (file-name-as-directory
   (expand-file-name
    (or (tlaplus-model-directory model)
        (and (tlaplus-model-spec model)
             (file-name-directory (expand-file-name (tlaplus-model-spec model))))
        default-directory))))

(defun tlaplus-model-checker-object (model &optional default)
  "Return the `tlaplus-checker' for MODEL.
That is MODEL's own checker, else DEFAULT, else `tlaplus-checker'."
  (tlaplus-checker-get (or (tlaplus-model-checker model) default tlaplus-checker)))

(defun tlaplus--path-from (file dir)
  "Return FILE as a tool argument for a process running in DIR.
Files inside DIR are relative; others are absolute, because a relative
path climbing out of DIR breaks when DIR is reached through a symbolic
link (e.g. macOS's /var -> /private/var)."
  (let ((file (expand-file-name file dir)))
    (if (string-prefix-p (file-name-as-directory (expand-file-name dir)) file)
        (file-relative-name file dir)
      (file-local-name file))))

(defun tlaplus-model-invocation (model &optional metadir checker)
  "Return (COMMAND . ENVIRONMENT) checking MODEL.
METADIR, when non-nil, is passed as -metadir to checkers taking it.
CHECKER is the default checker name, see `tlaplus-model-checker-object'."
  (let ((dir (tlaplus-model-default-directory model)))
    (if-let* ((cmd (tlaplus-model-command model)))
        (cons (list shell-file-name shell-command-switch cmd)
              (tlaplus-process-environment dir))
      (let ((spec (tlaplus-model-spec model))
            (cfg (tlaplus-model-config model)))
        (unless spec (error "Model %s has no spec" (tlaplus-model-display-name model)))
        (tlaplus-checker-invocation
         (tlaplus-model-checker-object model checker)
         (tlaplus--path-from spec dir)
         :config (and cfg (tlaplus--path-from cfg dir))
         :arguments (tlaplus-model-arguments model)
         :metadir metadir
         :directory dir)))))

(defun tlaplus-model-command-line (model &optional metadir checker)
  "Return the command line (a list) checking MODEL.
METADIR and CHECKER are as for `tlaplus-model-invocation'."
  (car (tlaplus-model-invocation model metadir checker)))

(defun tlaplus--metadir-for (model &optional checker)
  "Return the metadir to use for MODEL and whether it is temporary.
A temporary metadir is created on the host where MODEL runs (see
`make-nearby-temp-file'), so remote runs get a remote directory.
None is made for commands or checkers without -metadir; checkers
needing one (metadir `always') get a temporary one even when
`tlaplus-tlc-metadir' is nil.  CHECKER is the default checker name."
  (let ((wants (and (not (tlaplus-model-command model))
                    (tlaplus-checker-metadir
                     (tlaplus-model-checker-object model checker))))
        (temp (lambda ()
                (let ((default-directory (tlaplus-model-default-directory model)))
                  (cons (make-nearby-temp-file "tlaplus-states-" t) t)))))
    (cond
     ((not wants) (cons nil nil))
     ((stringp tlaplus-tlc-metadir)
      (cons (expand-file-name tlaplus-tlc-metadir
                              (tlaplus-model-default-directory model))
            nil))
     ((or (eq tlaplus-tlc-metadir 'temp) (eq wants 'always)) (funcall temp))
     (t (cons nil nil)))))

(defun tlaplus--make-result (model output exit-code &optional checker)
  "Return a `tlaplus-result' for MODEL from OUTPUT and EXIT-CODE.
CHECKER is the default checker name; its classifier reads OUTPUT."
  (let ((c (if (tlaplus-model-command model)
               (tlaplus-tlc-classify output exit-code t)
             (funcall (tlaplus-checker-classify
                       (tlaplus-model-checker-object model checker))
                      output exit-code nil))))
    (tlaplus-result-create :model model :exit-code exit-code
                           :status (plist-get c :status)
                           :message (plist-get c :message)
                           :states (plist-get c :states)
                           :distinct (plist-get c :distinct))))

;;;; Synchronous runs

(defun tlaplus-tlc-run-sync (model &optional checker)
  "Check MODEL synchronously and return a `tlaplus-result'.
CHECKER names the checker for a MODEL that names none.  The output is
in the buffer \" *tlaplus-output*\"."
  (let* ((dir (tlaplus-model-default-directory model))
         (default-directory dir)
         (meta (tlaplus--metadir-for model checker))
         (invocation (tlaplus-model-invocation model (car meta) checker))
         (cmd (car invocation))
         (process-environment (cdr invocation))
         (buf (get-buffer-create " *tlaplus-output*")))
    (unwind-protect
        (tlaplus--with-environment buf
          ;; `process-file' runs in the output buffer's own directory.
          (setq default-directory dir)
          (erase-buffer)
          (let* ((code (apply #'process-file (car cmd) nil t nil (cdr cmd)))
                 (output (buffer-string))
                 (report (tlaplus--run-report model output (car meta) checker)))
            (when report
              (goto-char (point-max))
              (insert "\n" (string-trim-right report) "\n"))
            (tlaplus--make-result model output code checker)))
      (when (cdr meta) (delete-directory (car meta) t)))))

;;;; Compilation mode for TLC and SANY output

(defvar tlaplus-tlc-font-lock-keywords
  `((,(rx bol "Error: " (+ nonl)) . 'tlaplus-fail-face)
    (,(rx bol "Model checking completed. No error has been found.")
     . 'tlaplus-pass-face)
    (,(rx bol "State " (+ digit) ":") . font-lock-function-name-face)
    (,(rx bol "=== " (+ nonl)) . font-lock-keyword-face)
    (,(rx bol (group (+ (in "A-Za-z0-9_"))) " = ") 1 font-lock-variable-name-face)
    (,(rx bol "/\\ " (group (+ (in "A-Za-z0-9_"))) " = ")
     1 font-lock-variable-name-face))
  "Extra font-lock keywords for `tlaplus-tlc-mode'.")

(define-compilation-mode tlaplus-tlc-mode "TLC"
  "Mode for TLC and SANY output.
Locations in error traces and parse errors are navigable with
\\[next-error]; states can be folded with `outline-minor-mode'."
  (setq-local compilation-error-regexp-alist-alist
              (tlaplus-checker-error-regexp-alist))
  (setq-local compilation-error-regexp-alist
              (mapcar #'car compilation-error-regexp-alist-alist))
  (setq-local compilation-mode-font-lock-keywords
              (append tlaplus-tlc-font-lock-keywords
                      compilation-mode-font-lock-keywords))
  (setq-local outline-regexp "=== \\|State [0-9]+:")
  (setq-local compilation-scroll-output 'first-error))

;;;; Asynchronous runs

(defvar tlaplus--last-run nil
  "The last run started by `tlaplus-tlc-run', as (MODELS . KEYS).
KEYS are the :title and :checker it was started with.")

(defvar tlaplus--last-run-settings nil
  "The buffer-local settings the last run inherited.
See `tlaplus--local-settings'.")

(defvar-local tlaplus--queue nil
  "Models still to run in this buffer.")

(defvar-local tlaplus--results nil
  "Results collected so far in this buffer, most recent first.")

(defvar-local tlaplus--total 0
  "Number of models in the current run.")

(defvar-local tlaplus--title nil
  "Title of the current run.")

(defvar-local tlaplus--current nil
  "Plist describing the model currently running in this buffer.")

(defvar-local tlaplus--checker nil
  "Checker used by the current run for models that name none.")

(defvar-local tlaplus--finish-callback nil
  "Function called with the results when the current run ends.")

(defun tlaplus--insert (&rest strings)
  "Insert STRINGS at the end of the current buffer, ignoring read-only."
  (let ((inhibit-read-only t))
    (save-excursion
      (goto-char (point-max))
      (apply #'insert strings))))

(defun tlaplus--update-mode-line ()
  "Show run progress in the mode line."
  (setq mode-line-process
        (if tlaplus--current
            (format ":run %d/%d" (1+ (length tlaplus--results)) tlaplus--total)
          (let ((fails (seq-count (lambda (r) (not (eq (tlaplus-result-status r)
                                                       'pass)))
                                  tlaplus--results)))
            (propertize (if (zerop fails) ":pass" (format ":%d failed" fails))
                        'face (if (zerop fails)
                                  'tlaplus-pass-face 'tlaplus-fail-face)))))
  (force-mode-line-update))

(defun tlaplus--start-next (buffer)
  "Start the next queued model in BUFFER, or finish the run."
  (with-current-buffer buffer
    (if (null tlaplus--queue)
        (tlaplus--finish buffer)
      (let* ((model (pop tlaplus--queue))
             (dir (tlaplus-model-default-directory model))
             (default-directory dir)
             (meta (cons nil nil))
             (invocation
              (condition-case err
                  (progn
                    (setq meta (tlaplus--metadir-for model tlaplus--checker))
                    (tlaplus-model-invocation model (car meta) tlaplus--checker))
                (error (list :error (error-message-string err)))))
             (cmd (car invocation)))
        (tlaplus--insert
         (format "\n=== %s%s%s\n" (tlaplus-model-display-name model)
                 (if-let* ((cfg (tlaplus-model-config model)))
                     (format " (%s)" (file-relative-name cfg dir))
                   "")
                 (if (tlaplus-model-command model)
                     ""
                   (format " [%s]" (or (tlaplus-model-checker model)
                                       tlaplus--checker tlaplus-checker))))
         ;; Recognised by `compilation-directory-matcher', so locations
         ;; in this model's output resolve against its own directory.
         (format "tlaplus: Entering directory '%s'\n" dir))
        (if (eq (car invocation) :error)
            ;; The command could not be built (e.g. the tools are missing).
            (progn
              (when (cdr meta) (delete-directory (car meta) t))
              (tlaplus--insert (cadr invocation) "\n")
              (push (tlaplus-result-create :model model :status 'error
                                           :message (cadr invocation))
                    tlaplus--results)
              (tlaplus--start-next buffer))
          (tlaplus--insert (combine-and-quote-strings cmd) "\n\n")
          (let* ((process-environment (cdr invocation))
                 (start (point-max))
                 (proc (make-process
                        :name "tlaplus"
                        :buffer buffer
                        :command cmd
                        :file-handler t
                        :noquery t
                        :connection-type 'pipe
                        :filter #'compilation-filter
                        :sentinel #'tlaplus--sentinel)))
            (set-marker (process-mark proc) (point-max) buffer)
            (when (cdr meta) (process-put proc 'tlaplus-metadir (car meta)))
            (process-put proc 'tlaplus-rundir (car meta))
            (setq tlaplus--current
                  (list :model model :start (copy-marker start)))
            (tlaplus--update-mode-line)))))))

(defun tlaplus--cleanup-process (proc)
  "Delete the temporary metadir of PROC, if any."
  (when-let* ((meta (process-get proc 'tlaplus-metadir)))
    (process-put proc 'tlaplus-metadir nil)
    (ignore-errors (delete-directory meta t))))

(defun tlaplus--run-report (model output rundir &optional checker)
  "Return the checker's report on MODEL's run in RUNDIR, or nil.
OUTPUT is the run's output; CHECKER the default checker name."
  (unless (or (tlaplus-model-command model) (null rundir))
    (when-let* ((fn (tlaplus-checker-report
                     (tlaplus-model-checker-object model checker))))
      (ignore-errors (funcall fn output rundir)))))

(defun tlaplus--sentinel (proc _event)
  "Record the result of PROC and continue with the next model."
  (when (memq (process-status proc) '(exit signal))
    (let ((buffer (process-buffer proc)))
      (unwind-protect
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (let* ((current tlaplus--current)
                     (model (plist-get current :model))
                     (output (buffer-substring-no-properties
                              (plist-get current :start) (point-max)))
                     (code (process-exit-status proc))
                     (result (tlaplus--make-result model output code tlaplus--checker))
                     ;; Read artifacts (e.g. counterexamples) before cleanup.
                     (report (tlaplus--run-report model output
                                                  (process-get proc 'tlaplus-rundir)
                                                  tlaplus--checker)))
                (when report (tlaplus--insert "\n" (string-trim-right report) "\n"))
                (push result tlaplus--results)
                (setq tlaplus--current nil)
                (tlaplus--insert
                 (format "\n%s %s (exit %s)%s\n"
                         (tlaplus--status-label result)
                         (tlaplus-model-display-name model) code
                         (if (and (eq (tlaplus-result-status result) 'pass)
                                  (tlaplus-result-message result))
                             (concat ": " (tlaplus-result-message result))
                           ""))))))
        ;; Clean up even when the output buffer has been killed.
        (tlaplus--cleanup-process proc))
      (when (buffer-live-p buffer)
        (tlaplus--start-next buffer)))))

(defun tlaplus--status-label (result)
  "Return a propertized PASS/FAIL/ERROR label for RESULT."
  (pcase (tlaplus-result-status result)
    ('pass (propertize "PASS " 'face 'tlaplus-pass-face))
    ('fail (propertize "FAIL " 'face 'tlaplus-fail-face))
    (_ (propertize "ERROR" 'face 'tlaplus-fail-face))))

(defun tlaplus-results-summary (results)
  "Return a one-line summary of RESULTS."
  (let ((pass (seq-count (lambda (r) (eq (tlaplus-result-status r) 'pass)) results)))
    (format "%d passed, %d failed (%d model%s)"
            pass (- (length results) pass) (length results)
            (if (= 1 (length results)) "" "s"))))

(defun tlaplus--finish (buffer)
  "Insert the summary of the run in BUFFER and notify listeners."
  (with-current-buffer buffer
    (let ((results (reverse tlaplus--results)))
      (tlaplus--insert (format "\n=== %s: %s\n" (or tlaplus--title "TLA+")
                               (tlaplus-results-summary results)))
      (dolist (r results)
        (tlaplus--insert
         (format "%s %-24s %s\n"
                 (tlaplus--status-label r)
                 (tlaplus-model-display-name (tlaplus-result-model r))
                 (cond ((not (eq (tlaplus-result-status r) 'pass))
                        (or (tlaplus-result-message r) ""))
                       ((tlaplus-result-distinct r)
                        (format "%d distinct states" (tlaplus-result-distinct r)))
                       ;; e.g. a bounded check's "no error up to length 10"
                       (t (or (tlaplus-result-message r) ""))))))
      (tlaplus--update-mode-line)
      (message "%s: %s" (or tlaplus--title "TLA+") (tlaplus-results-summary results))
      (when tlaplus--finish-callback
        (funcall tlaplus--finish-callback results))
      (run-hook-with-args 'tlaplus-run-finished-functions results))))

(cl-defun tlaplus-tlc-run (models &key title checker callback (display t))
  "Check MODELS (a list of `tlaplus-model') one after another.
Output goes to `tlaplus-tlc-buffer-name' in `tlaplus-tlc-mode'.  TITLE
labels the run.  CHECKER names the checker for models that name none
\(default: `tlaplus-checker').  CALLBACK, if non-nil, is called with the
list of `tlaplus-result's when all models have finished.  When DISPLAY
is non-nil (the default) the buffer is displayed.  Return the buffer."
  (when checker (tlaplus-checker-get checker))
  (unless models (user-error "No TLA+ models to run"))
  (let ((buffer (get-buffer-create tlaplus-tlc-buffer-name))
        ;; The models are run from BUFFER, which must see the settings
        ;; (.dir-locals.el, a per-project environment) of this one.
        (settings (tlaplus--local-settings)))
    (when-let* ((proc (get-buffer-process buffer)))
      (when (process-live-p proc)
        (if (or noninteractive
                (yes-or-no-p "A TLA+ run is in progress; kill it? "))
            (progn (set-process-sentinel proc #'ignore)
                   (delete-process proc)
                   (tlaplus--cleanup-process proc))
          (user-error "TLA+ run in progress"))))
    (setq tlaplus--last-run (list models :title title :checker checker)
          tlaplus--last-run-settings settings)
    (with-current-buffer buffer
      (let ((inhibit-read-only t)) (erase-buffer))
      (tlaplus-tlc-mode)
      (tlaplus--apply-settings settings)
      (setq tlaplus--queue (copy-sequence models)
            tlaplus--results nil
            tlaplus--total (length models)
            tlaplus--title title
            tlaplus--current nil
            tlaplus--checker checker
            tlaplus--finish-callback callback)
      (tlaplus--insert (format "%s started at %s\n" (or title "TLA+ run")
                               (format-time-string "%F %T"))))
    (when display (display-buffer buffer))
    (tlaplus--start-next buffer)
    buffer))

(defun tlaplus-tlc-rerun ()
  "Re-run the last TLA+ models."
  (interactive)
  (unless tlaplus--last-run (user-error "Nothing has been run yet"))
  ;; With the settings of the buffer the run was started from.
  (let ((settings tlaplus--last-run-settings))
    (with-temp-buffer
      (tlaplus--apply-settings settings)
      (apply #'tlaplus-tlc-run tlaplus--last-run))))

;;;; SANY and the REPL

;;;###autoload
(defun tlaplus-sany-check (&optional file)
  "Parse FILE (default: the current buffer's file) via `compile'.
The parser is the one `tlaplus-parser' selects, SANY by default."
  (interactive)
  (let ((file (or file buffer-file-name (user-error "Buffer is not visiting a file"))))
    (when (and (called-interactively-p 'any) (buffer-modified-p)
               (equal file buffer-file-name))
      (save-buffer))
    (let* ((default-directory (file-name-directory (expand-file-name file)))
           (parser (tlaplus-parser-get))
           (invocation (tlaplus-parser-invocation
                        parser (file-name-nondirectory file) default-directory))
           ;; Read by `compilation-start' here, unlike `process-environment',
           ;; which it reads in the compilation buffer.
           (compilation-environment (cdr invocation))
           (compilation-buffer-name-function (lambda (_) "*tlaplus-sany*")))
      (compilation-start
       (concat (combine-and-quote-strings (car invocation))
               ;; Keep only the report when it is on standard error.
               (if (eq (tlaplus-parser-stream parser) 'stderr) " 2>&1 >/dev/null" ""))
       #'tlaplus-tlc-mode))))

;;;###autoload
(defun tlaplus-repl ()
  "Start (or switch to) the TLA+ REPL."
  (interactive)
  (let ((buffer (get-buffer-create "*tlaplus-repl*")))
    (unless (comint-check-proc buffer)
      (let ((cmd (tlaplus-tool-command 'repl))
            (settings (tlaplus--local-settings))
            (env (tlaplus-process-environment)))
        ;; comint starts the process from BUFFER, with its environment.
        (with-current-buffer buffer
          (tlaplus--apply-settings settings)
          (setq-local process-environment env))
        (apply #'make-comint-in-buffer "tlaplus-repl" buffer (car cmd) nil (cdr cmd))
        (with-current-buffer buffer
          (setq-local comint-prompt-regexp "^(tla\\+) ")
          (setq-local comint-process-echoes nil))))
    (pop-to-buffer buffer)))

(provide 'tlaplus-tlc)
;;; tlaplus-tlc.el ends here
