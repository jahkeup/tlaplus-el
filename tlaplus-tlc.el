;;; tlaplus-tlc.el --- Run TLC, SANY and the REPL from Emacs  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Jacob Vallejo

;; Author: Jacob Vallejo <jake@jahkeup.com>
;; URL: https://github.com/jahkeup/tlaplus-el

;; This file is not part of GNU Emacs.

;; SPDX-License-Identifier: GPL-3.0-or-later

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
(require 'compile)
(require 'comint)
(require 'subr-x)

(defcustom tlaplus-tlc-arguments '("-workers" "auto" "-noGenerateSpecTE")
  "Extra arguments passed to TLC for every model."
  :group 'tlaplus
  :type '(repeat string))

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

(defface tlaplus-pass-face '((t :inherit success :weight bold))
  "Face for passing models in run summaries."
  :group 'tlaplus)

(defface tlaplus-fail-face '((t :inherit error :weight bold))
  "Face for failing models in run summaries."
  :group 'tlaplus)

;;;; Models and results

(cl-defstruct (tlaplus-model (:constructor tlaplus-model-create)
                             (:copier nil))
  "Something to check with TLC.
NAME labels it in summaries.  SPEC is the .tla file and CONFIG the TLC
configuration (nil to let TLC use SPEC's .cfg).  ARGUMENTS are extra TLC
arguments.  When COMMAND (a shell command string) is non-nil it is run
instead of TLC, in DIRECTORY, and judged by its exit status."
  name spec config arguments command directory)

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

(defun tlaplus-model-command-line (model &optional metadir)
  "Return the command line (a list) checking MODEL.
METADIR, when non-nil, is passed to TLC as -metadir."
  (if-let* ((cmd (tlaplus-model-command model)))
      (list shell-file-name shell-command-switch cmd)
    (let ((spec (tlaplus-model-spec model))
          (cfg (tlaplus-model-config model))
          (dir (tlaplus-model-default-directory model)))
      (unless spec (error "Model %s has no spec" (tlaplus-model-display-name model)))
      (apply #'tlaplus-tool-command 'tlc
             (append tlaplus-tlc-arguments
                     (tlaplus-model-arguments model)
                     (and metadir (list "-metadir" (file-local-name metadir)))
                     (and cfg (list "-config"
                                    (file-relative-name (expand-file-name cfg dir)
                                                        dir)))
                     (list (file-relative-name (expand-file-name spec dir) dir)))))))

(defun tlaplus--metadir-for (model)
  "Return the metadir to use for MODEL and whether it is temporary.
A temporary metadir is created on the host where MODEL runs (see
`make-nearby-temp-file'), so remote runs get a remote directory."
  (pcase tlaplus-tlc-metadir
    ('nil (cons nil nil))
    ('temp (if (tlaplus-model-command model)
               (cons nil nil)
             (let ((default-directory (tlaplus-model-default-directory model)))
               (cons (make-nearby-temp-file "tlaplus-states-" t) t))))
    ((pred stringp)
     (cons (expand-file-name tlaplus-tlc-metadir
                             (tlaplus-model-default-directory model))
           nil))))

;;;; Output classification

(defconst tlaplus-tlc-exit-codes
  '((0 . "success") (10 . "assumption violated") (11 . "deadlock reached")
    (12 . "safety violation") (13 . "liveness violation")
    (14 . "assertion failed") (75 . "spec parse error")
    (76 . "config parse error") (77 . "state space too large")
    (150 . "TLC error") (151 . "configuration error") (152 . "system error")
    (153 . "TLC failure") (255 . "fatal error"))
  "Known TLC exit statuses.")

(defconst tlaplus--sany-detail-re
  (rx bol (or "Lexical error" "Encountered" "Cannot find" "Unknown operator"
              "Could not parse")
      (+ nonl))
  "Regexp matching the most useful line of a SANY failure.")

(defun tlaplus--error-paragraph (output start)
  "Return the error message in OUTPUT beginning at START as one line.
Continuation lines are joined until a blank line or the next message."
  (let ((lines nil) (pos start) (done nil))
    (while (and (not done) (< pos (length output)))
      (let* ((eol (or (string-search "\n" output pos) (length output)))
             (line (string-trim (substring output pos eol))))
        (if (or (string-empty-p line)
                (and lines (string-match-p
                            (rx bos (or "Error:" "State " "Finished" "The behavior"
                                        (seq (+ digit) " states")))
                            line)))
            (setq done t)
          (push line lines)
          (setq pos (1+ eol)))))
    (truncate-string-to-width (string-join (nreverse lines) " ") 240 nil nil "...")))

(defun tlaplus-tlc-classify (output exit-code &optional command-p)
  "Return a plist describing TLC OUTPUT that ended with EXIT-CODE.
The plist has :status, :message, :states and :distinct.  With
COMMAND-P the output came from a plain command, so only EXIT-CODE
matters."
  (let ((status
         (cond
          ((and (eql exit-code 0)
                (or command-p
                    (not (string-match-p "^Error: " output))))
           'pass)
          ((or command-p (and (integerp exit-code) (<= 10 exit-code 14)))
           'fail)
          ;; Older TLC releases exit 0 on violations; trust the output.
          ((and (eql exit-code 0)
                (string-match-p
                 (rx bol "Error: " (or "Invariant" "Deadlock" "Temporal"
                                       "Action property" "The first argument of Assert"
                                       "Assumption"))
                 output))
           'fail)
          (t 'error)))
        message states distinct)
    (when (string-match (rx bol "Error: " (group (+ nonl))) output)
      (setq message (tlaplus--error-paragraph output (match-beginning 1))))
    (when (and message (string-prefix-p "Parsing or semantic" message)
               (string-match tlaplus--sany-detail-re output))
      (setq message (concat message " " (match-string 0 output))))
    (unless message
      (cond ((eq status 'pass) nil)
            ((string-match tlaplus--sany-detail-re output)
             (setq message (match-string 0 output)))
            (t (setq message (or (alist-get exit-code tlaplus-tlc-exit-codes)
                                 (format "exited with status %s" exit-code))))))
    (when (string-match (rx bol (group (+ digit)) " states generated, "
                            (group (+ digit)) " distinct states found")
                        output)
      (setq states (string-to-number (match-string 1 output))
            distinct (string-to-number (match-string 2 output))))
    (list :status status :message message :states states :distinct distinct)))

(defun tlaplus--make-result (model output exit-code)
  "Return a `tlaplus-result' for MODEL from OUTPUT and EXIT-CODE."
  (let ((c (tlaplus-tlc-classify output exit-code (tlaplus-model-command model))))
    (tlaplus-result-create :model model :exit-code exit-code
                           :status (plist-get c :status)
                           :message (plist-get c :message)
                           :states (plist-get c :states)
                           :distinct (plist-get c :distinct))))

;;;; Synchronous runs

(defun tlaplus-tlc-run-sync (model)
  "Check MODEL synchronously and return a `tlaplus-result'.
The output is available as the result's message and in the buffer
\" *tlaplus-output*\"."
  (let* ((dir (tlaplus-model-default-directory model))
         (default-directory dir)
         (meta (tlaplus--metadir-for model))
         (cmd (tlaplus-model-command-line model (car meta)))
         (process-environment (tlaplus-process-environment dir))
         (buf (get-buffer-create " *tlaplus-output*")))
    (unwind-protect
        (with-current-buffer buf
          ;; `process-file' runs in the output buffer's own directory.
          (setq default-directory dir)
          (erase-buffer)
          (let ((code (apply #'process-file (car cmd) nil t nil (cdr cmd))))
            (tlaplus--make-result model (buffer-string) code)))
      (when (cdr meta) (delete-directory (car meta) t)))))

;;;; Compilation mode for TLC and SANY output

(defun tlaplus--sany-current-file ()
  "Return the file SANY was parsing at the current match, for compilation."
  (save-match-data
    (save-excursion
      (when (re-search-backward "^Parsing file \\([^ \n]+\\.tla\\)" nil t)
        (list (match-string-no-properties 1))))))

(defconst tlaplus-tlc-error-regexp-alist-alist
  `((tlaplus-location
     ,(rx (? (group "State " (+ digit) ": <" (*? (not (in ">\n")))))
          (in "Ll") "ine " (group (+ digit)) ", col" (? "umn") " "
          (group (+ digit)) " to line " (group (+ digit)) ", col" (? "umn") " "
          (group (+ digit)) " " (or "of module" "in") " "
          (group (+ (in "A-Za-z0-9_"))))
     ;; Trace states are warnings so `next-error' visits them.
     (6 "%s.tla") (2 . 4) (3 . 5) (1 . nil))
    (tlaplus-sany-parse
     ,(rx bol (or "Encountered " "Lexical error ") (*? nonl)
          "at line " (group (+ digit)) ", column " (group (+ digit)))
     tlaplus--sany-current-file 1 2 2))
  "Compilation error regexps for TLC and SANY output.")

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
              tlaplus-tlc-error-regexp-alist-alist)
  (setq-local compilation-error-regexp-alist
              (mapcar #'car tlaplus-tlc-error-regexp-alist-alist))
  (setq-local compilation-mode-font-lock-keywords
              (append tlaplus-tlc-font-lock-keywords
                      compilation-mode-font-lock-keywords))
  (setq-local outline-regexp "=== \\|State [0-9]+:")
  (setq-local compilation-scroll-output 'first-error))

;;;; Asynchronous runs

(defvar tlaplus--last-run nil
  "The last run started by `tlaplus-tlc-run', as (MODELS . TITLE).")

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
             (meta (tlaplus--metadir-for model))
             (cmd (condition-case err
                      (tlaplus-model-command-line model (car meta))
                    (error (list :error (error-message-string err))))))
        (tlaplus--insert
         (format "\n=== %s%s\n" (tlaplus-model-display-name model)
                 (if-let* ((cfg (tlaplus-model-config model)))
                     (format " (%s)" (file-relative-name cfg dir))
                   ""))
         ;; Recognised by `compilation-directory-matcher', so locations
         ;; in this model's output resolve against its own directory.
         (format "tlaplus: Entering directory '%s'\n" dir))
        (if (eq (car cmd) :error)
            ;; The command could not be built (e.g. the tools are missing).
            (progn
              (when (cdr meta) (delete-directory (car meta) t))
              (tlaplus--insert (cadr cmd) "\n")
              (push (tlaplus-result-create :model model :status 'error
                                           :message (cadr cmd))
                    tlaplus--results)
              (tlaplus--start-next buffer))
          (tlaplus--insert (combine-and-quote-strings cmd) "\n\n")
          (let* ((process-environment (tlaplus-process-environment dir))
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
            (setq tlaplus--current
                  (list :model model :start (copy-marker start)))
            (tlaplus--update-mode-line)))))))

(defun tlaplus--cleanup-process (proc)
  "Delete the temporary metadir of PROC, if any."
  (when-let* ((meta (process-get proc 'tlaplus-metadir)))
    (process-put proc 'tlaplus-metadir nil)
    (ignore-errors (delete-directory meta t))))

(defun tlaplus--sentinel (proc _event)
  "Record the result of PROC and continue with the next model."
  (when (memq (process-status proc) '(exit signal))
    ;; Clean up even when the output buffer has been killed.
    (tlaplus--cleanup-process proc)
    (let ((buffer (process-buffer proc)))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (let* ((current tlaplus--current)
                 (model (plist-get current :model))
                 (output (buffer-substring-no-properties
                          (plist-get current :start) (point-max)))
                 (code (process-exit-status proc))
                 (result (tlaplus--make-result model output code)))
            (push result tlaplus--results)
            (setq tlaplus--current nil)
            (tlaplus--insert
             (format "\n%s %s (exit %s)\n"
                     (tlaplus--status-label result)
                     (tlaplus-model-display-name model) code))
            (tlaplus--start-next buffer)))))))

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
                       (t "")))))
      (tlaplus--update-mode-line)
      (message "%s: %s" (or tlaplus--title "TLA+") (tlaplus-results-summary results))
      (when tlaplus--finish-callback
        (funcall tlaplus--finish-callback results))
      (run-hook-with-args 'tlaplus-run-finished-functions results))))

(cl-defun tlaplus-tlc-run (models &key title callback (display t))
  "Check MODELS (a list of `tlaplus-model') one after another.
Output goes to `tlaplus-tlc-buffer-name' in `tlaplus-tlc-mode'.  TITLE
labels the run.  CALLBACK, if non-nil, is called with the list of
`tlaplus-result's when all models have finished.  When DISPLAY is
non-nil (the default) the buffer is displayed.  Return the buffer."
  (unless models (user-error "No TLA+ models to run"))
  (let ((buffer (get-buffer-create tlaplus-tlc-buffer-name)))
    (when-let* ((proc (get-buffer-process buffer)))
      (when (process-live-p proc)
        (if (or noninteractive
                (yes-or-no-p "A TLA+ run is in progress; kill it? "))
            (progn (set-process-sentinel proc #'ignore)
                   (delete-process proc)
                   (tlaplus--cleanup-process proc))
          (user-error "TLA+ run in progress"))))
    (setq tlaplus--last-run (cons models title))
    (with-current-buffer buffer
      (let ((inhibit-read-only t)) (erase-buffer))
      (tlaplus-tlc-mode)
      (setq tlaplus--queue (copy-sequence models)
            tlaplus--results nil
            tlaplus--total (length models)
            tlaplus--title title
            tlaplus--current nil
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
  (tlaplus-tlc-run (car tlaplus--last-run) :title (cdr tlaplus--last-run)))

;;;; SANY and the REPL

;;;###autoload
(defun tlaplus-sany-check (&optional file)
  "Parse FILE (default: the current buffer's file) with SANY via `compile'."
  (interactive)
  (let ((file (or file buffer-file-name (user-error "Buffer is not visiting a file"))))
    (when (and (called-interactively-p 'any) (buffer-modified-p)
               (equal file buffer-file-name))
      (save-buffer))
    (let* ((default-directory (file-name-directory (expand-file-name file)))
           (process-environment (tlaplus-process-environment default-directory))
           (compilation-buffer-name-function (lambda (_) "*tlaplus-sany*")))
      (compilation-start
       (combine-and-quote-strings
        (tlaplus-tool-command 'sany (file-name-nondirectory file)))
       #'tlaplus-tlc-mode))))

;;;###autoload
(defun tlaplus-repl ()
  "Start (or switch to) the TLA+ REPL."
  (interactive)
  (let ((buffer (get-buffer-create "*tlaplus-repl*")))
    (unless (comint-check-proc buffer)
      (let ((cmd (tlaplus-tool-command 'repl))
            (process-environment (tlaplus-process-environment)))
        (apply #'make-comint-in-buffer "tlaplus-repl" buffer (car cmd) nil (cdr cmd))
        (with-current-buffer buffer
          (setq-local comint-prompt-regexp "^(tla\\+) ")
          (setq-local comint-process-echoes nil))))
    (pop-to-buffer buffer)))

(provide 'tlaplus-tlc)
;;; tlaplus-tlc.el ends here
