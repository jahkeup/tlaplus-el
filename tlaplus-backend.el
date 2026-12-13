;;; tlaplus-backend.el --- Pluggable implementations of the TLA+ tools  -*- lexical-binding: t; -*-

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

;; The rest of the package works with `tlaplus-model's and
;; `tlaplus-result's; this file is where they meet a concrete tool.
;;
;; A *checker* (`tlaplus-define-checker') runs models: it names a tool of
;; `tlaplus-tool-programs', the variable holding its default arguments,
;; how module directories are passed (a JVM property or command-line
;; flags), whether it takes -metadir, how its output and exit status
;; become a result, and any `compilation-mode' regexps for its messages.
;; A *parser* (`tlaplus-define-parser') checks syntax for Flymake and
;; `tlaplus-sany-check' and must report errors as SANY does.
;;
;; The defaults are the Java tools of TLA+ 1.8 (`tlc' and `sany').  Tools
;; that reproduce TLC's command line, messages and exit codes need only a
;; definition; `tla-rs' (https://github.com/bbcvc/tla-rs) is provided.
;; Choose with `tlaplus-checker' and `tlaplus-parser', per project in
;; .dir-locals.el, or per model with :checker.

;;; Code:

(require 'tlaplus-core)

;;;; TLC's output, the format checkers are expected to produce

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


;;;; Module directories

(defun tlaplus-library-java-property (dirs)
  "Pass module DIRS through the TLA-Library JVM property.
Return a plist with :env, see `tlaplus-define-checker'."
  (list :env (tlaplus-java-library-environment dirs)))

(defun tlaplus-library-property-argument (dirs)
  "Pass module DIRS as one -DTLA-Library=DIR:DIR command-line argument.
For implementations that accept TLC's JVM property as an option.
Return a plist with :args, see `tlaplus-define-checker'."
  (list :args (and dirs
                   (list (concat "-DTLA-Library="
                                 (mapconcat #'file-local-name dirs path-separator))))))

(defun tlaplus-library-flag (flag)
  "Return a :library function passing each module directory after FLAG."
  (lambda (dirs)
    (list :args (mapcan (lambda (d) (list flag (file-local-name d))) dirs))))

;;;; Checkers

(cl-defstruct (tlaplus-checker (:constructor tlaplus-checker--create)
                               (:copier nil))
  "A model checker implementation; see `tlaplus-define-checker'."
  name tool arguments library metadir classify error-regexps documentation
  invocation-function report)

(defvar tlaplus-checkers nil
  "Registered model checkers, an alist of (NAME . `tlaplus-checker').")

(cl-defun tlaplus-define-checker (name &key tool arguments
                                       (library #'tlaplus-library-java-property)
                                       (metadir t)
                                       (classify #'tlaplus-tlc-classify)
                                       error-regexps documentation
                                       invocation report)
  "Register the model checker NAME (a symbol) and return NAME.
TOOL is its key in `tlaplus-tool-programs'.  ARGUMENTS is a variable
holding its default arguments.  LIBRARY is a function of a list of
module directories returning a plist with :args (extra arguments) and
:env (extra environment entries).  METADIR non-nil means it takes
TLC's -metadir option; `always' means a run directory is needed even
when `tlaplus-tlc-metadir' is nil.  CLASSIFY is called like
`tlaplus-tlc-classify'.  ERROR-REGEXPS are extra entries for
`compilation-error-regexp-alist-alist'.  DOCUMENTATION describes it.

INVOCATION, for checkers whose command line is not TLC's, is called
with the spec and the keys of `tlaplus-checker-invocation' (plus
:defaults, the merged default and model arguments, and :library-args)
and returns the arguments.  REPORT is called with the output and the
run directory after a run, before the directory is removed, and may
return text (e.g. a counterexample) to append to the output."
  (unless (and tool (symbolp tool)) (error "Checker %s needs a :tool" name))
  (setf (alist-get name tlaplus-checkers)
        (tlaplus-checker--create :name name :tool tool :arguments arguments
                                 :library library :metadir metadir
                                 :classify classify :error-regexps error-regexps
                                 :documentation documentation
                                 :invocation-function invocation :report report))
  name)

(defun tlaplus--registered-checker-p (value)
  "Return non-nil if VALUE names a registered checker."
  (and (symbolp value) (assq value tlaplus-checkers) t))

(defcustom tlaplus-checker 'tlc
  "The model checker used for models that do not name one.
A name registered with `tlaplus-define-checker', such as `tlc' (the
Java TLC of TLA+ 1.8) or `tla-rs'."
  :group 'tlaplus
  :type '(symbol :tag "Checker")
  ;; Choosing among registered checkers only selects programs the user
  ;; configured in `tlaplus-tool-programs'.
  :safe #'tlaplus--registered-checker-p)

(defun tlaplus-checker-get (&optional name)
  "Return the checker NAME, by default the one named by `tlaplus-checker'."
  (let ((name (or name tlaplus-checker)))
    (or (alist-get name tlaplus-checkers)
        (user-error "Unknown TLA+ checker: %S (see `tlaplus-checkers')" name))))

(defun tlaplus-checker-names ()
  "Return the names of the registered checkers."
  (mapcar #'car tlaplus-checkers))

(defun tlaplus--option-name (arg)
  "Return the option name of ARG (\"--length\" for \"--length=3\"), or nil."
  (and (string-prefix-p "-" arg)
       (car (split-string arg "="))))

(defun tlaplus--option-names (args)
  "Return the option names (\"-workers\", \"--length\") appearing in ARGS."
  (delq nil (mapcar #'tlaplus--option-name args)))

(defun tlaplus-merge-arguments (defaults overrides)
  "Return DEFAULTS followed by OVERRIDES, dropping defaults OVERRIDES replace.
An option of DEFAULTS (with its value, when the next element is not an
option) is dropped when OVERRIDES give the same option, so it appears
once.  TLC lets the last occurrence win; some implementations reject
repeated options."
  (let ((replaced (tlaplus--option-names overrides))
        (kept nil))
    (while defaults
      (let ((arg (pop defaults)))
        (cond
         ;; --opt=value: the value is part of the argument.
         ((and (string-search "=" arg) (member (tlaplus--option-name arg) replaced)))
         ((member arg replaced)
          ;; Skip its value too.
          (when (and defaults (not (string-prefix-p "-" (car defaults))))
            (pop defaults)))
         (t (push arg kept)))))
    (append (nreverse kept) overrides)))

(defun tlaplus-checker-invocation (checker spec &rest keys)
  "Return (COMMAND . ENVIRONMENT) for CHECKER checking SPEC.
KEYS are :config, :arguments (extra arguments), :metadir and
:directory (where module paths are resolved).  ENVIRONMENT is the
complete process environment to use."
  (let* ((dir (or (plist-get keys :directory) default-directory))
         (lib (funcall (tlaplus-checker-library checker)
                       (tlaplus--library-directories dir)))
         (metadir (and (tlaplus-checker-metadir checker) (plist-get keys :metadir)))
         (config (plist-get keys :config))
         (defaults (and (tlaplus-checker-arguments checker)
                        (symbol-value (tlaplus-checker-arguments checker))))
         (merged (tlaplus-merge-arguments defaults (plist-get keys :arguments))))
    (cons (apply #'tlaplus-tool-command (tlaplus-checker-tool checker)
                 (if-let* ((fn (tlaplus-checker-invocation-function checker)))
                     (apply fn spec :defaults merged :library-args (plist-get lib :args)
                            :library lib :metadir metadir keys)
                   (append merged
                           (and metadir (list "-metadir" (file-local-name metadir)))
                           (and config (list "-config" config))
                           (plist-get lib :args)
                           (list spec))))
          (append (plist-get lib :env) process-environment))))

(defun tlaplus-checker-error-regexp-alist ()
  "Return the compilation regexps for TLC's format and every checker."
  (append tlaplus-tlc-error-regexp-alist-alist
          (mapcan (lambda (c) (copy-sequence (tlaplus-checker-error-regexps (cdr c))))
                  tlaplus-checkers)))

(defcustom tlaplus-tlc-arguments '("-workers" "auto" "-noGenerateSpecTE")
  "Extra arguments passed to TLC for every model."
  :group 'tlaplus
  :type '(repeat string))

(defcustom tlaplus-tla-rs-arguments '("-workers" "auto")
  "Extra arguments passed to tla-rs for every model."
  :group 'tlaplus
  :type '(repeat string))

(tlaplus-define-checker
 'tlc
 :tool 'tlc
 :arguments 'tlaplus-tlc-arguments
 :documentation "TLC from the Java TLA+ tools (tla2tools.jar).")

(defcustom tlaplus-everystate-arguments '("-workers" "auto")
  "Extra arguments passed to everystate for every model."
  :group 'tlaplus
  :type '(repeat string))

(tlaplus-define-checker
 'everystate
 :tool 'everystate
 :arguments 'tlaplus-everystate-arguments
 ;; Module directories as TLC's property, given as an argument; states
 ;; are kept in memory (-metadir is accepted and ignored).
 :library #'tlaplus-library-property-argument
 :metadir nil
 :documentation "everystate, a Rust model checker with TLC's interface (experimental).")

(tlaplus-define-checker
 'tla-rs
 :tool 'tla-rs
 :arguments 'tlaplus-tla-rs-arguments
 ;; tla-rs searches -library directories; it keeps states in memory.
 :library (tlaplus-library-flag "-library")
 :metadir nil
 :documentation "tla-rs, a Rust model checker with TLC's interface (experimental).")

;;;; Apalache (functions in tlaplus-apalache.el)

(autoload 'tlaplus-apalache-check-invocation "tlaplus-apalache")
(autoload 'tlaplus-apalache-simulate-invocation "tlaplus-apalache")
(autoload 'tlaplus-apalache-classify "tlaplus-apalache")
(autoload 'tlaplus-apalache-report "tlaplus-apalache")

(defcustom tlaplus-apalache-length 10
  "Default bound on the number of steps Apalache explores (--length).
A model's :args may override it, e.g. (\"--length=20\")."
  :group 'tlaplus
  :type 'natnum
  :safe #'natnump)

(defcustom tlaplus-apalache-arguments nil
  "Extra arguments passed to `apalache-mc check' for every model."
  :group 'tlaplus
  :type '(repeat string))

(defcustom tlaplus-apalache-simulate-arguments '("--max-run=100")
  "Extra arguments passed to `apalache-mc simulate' for every model."
  :group 'tlaplus
  :type '(repeat string))

(defconst tlaplus-apalache-error-regexp-alist
  `((tlaplus-apalache
     ,(rx "[" (group (+ (not (in "]:\n"))) ".tla") ":" (group (+ digit)) ":"
          (group (+ digit)) "-" (group (+ digit)) ":" (group (+ digit)) "]")
     1 (2 . 4) (3 . 5) 2))
  "Compilation regexps for Apalache's locations: a file, line and column range.")

(defun tlaplus-apalache-library (dirs)
  "Hand module DIRS to Apalache's invocation, which stages them.
Apalache only looks for modules beside the spec."
  (list :stage dirs))

(tlaplus-define-checker
 'apalache
 :tool 'apalache
 :arguments 'tlaplus-apalache-arguments
 :library #'tlaplus-apalache-library
 ;; Apalache writes _apalache-out beside the spec unless given --out-dir.
 :metadir 'always
 :classify #'tlaplus-apalache-classify
 :invocation #'tlaplus-apalache-check-invocation
 :report #'tlaplus-apalache-report
 :error-regexps tlaplus-apalache-error-regexp-alist
 :documentation "Apalache: bounded symbolic model checking (SMT).")

(tlaplus-define-checker
 'apalache-simulate
 :tool 'apalache
 :arguments 'tlaplus-apalache-simulate-arguments
 :library #'tlaplus-apalache-library
 :metadir 'always
 :classify #'tlaplus-apalache-classify
 :invocation #'tlaplus-apalache-simulate-invocation
 :report #'tlaplus-apalache-report
 :error-regexps tlaplus-apalache-error-regexp-alist
 :documentation "Apalache's symbolic simulation of random runs.")

;;;; Parsers

(cl-defstruct (tlaplus-parser (:constructor tlaplus-parser--create)
                              (:copier nil))
  "A syntax checker reporting as SANY does; see `tlaplus-define-parser'."
  name tool arguments library stream documentation)

(defvar tlaplus-parsers nil
  "Registered parsers, an alist of (NAME . `tlaplus-parser').")

(defun tlaplus--registered-parser-p (value)
  "Return non-nil if VALUE names a registered parser."
  (and (symbolp value) (assq value tlaplus-parsers) t))

(defcustom tlaplus-parser 'sany
  "The parser used by Flymake and `tlaplus-sany-check'.
A name registered with `tlaplus-define-parser'."
  :group 'tlaplus
  :type '(symbol :tag "Parser")
  :safe #'tlaplus--registered-parser-p)

(defun tlaplus-parser-default-arguments (file library-args)
  "Return LIBRARY-ARGS followed by FILE, the arguments of a SANY-like parser."
  (append library-args (list file)))

(cl-defun tlaplus-define-parser (name &key tool
                                      (arguments #'tlaplus-parser-default-arguments)
                                      (library #'tlaplus-library-java-property)
                                      (stream 'stdout) documentation)
  "Register the parser NAME (a symbol) and return NAME.
TOOL is its key in `tlaplus-tool-programs'.  ARGUMENTS is called with
the file to check and the arguments LIBRARY produced, and returns the
complete arguments (see `tlaplus-parser-default-arguments').  LIBRARY is
as for
`tlaplus-define-checker'.  STREAM is `stdout' when the report is on
standard output (merged with standard error) or `stderr' when only
standard error holds it.  DOCUMENTATION describes it."
  (unless (and tool (symbolp tool)) (error "Parser %s needs a :tool" name))
  (setf (alist-get name tlaplus-parsers)
        (tlaplus-parser--create :name name :tool tool :arguments arguments
                                :library library :stream stream
                                :documentation documentation))
  name)

(defun tlaplus-parser-get (&optional name)
  "Return the parser NAME, by default the one named by `tlaplus-parser'."
  (let ((name (or name tlaplus-parser)))
    (or (alist-get name tlaplus-parsers)
        (user-error "Unknown TLA+ parser: %S (see `tlaplus-parsers')" name))))

(defun tlaplus-parser-invocation (parser file &optional directory extra-dirs)
  "Return (COMMAND . ENVIRONMENT) for PARSER checking FILE.
Module directories are EXTRA-DIRS plus `tlaplus-library-path' relative
to DIRECTORY's project."
  (let ((lib (funcall (tlaplus-parser-library parser)
                      (append extra-dirs (tlaplus--library-directories directory)))))
    (cons (apply #'tlaplus-tool-command (tlaplus-parser-tool parser)
                 (funcall (tlaplus-parser-arguments parser) file (plist-get lib :args)))
          (append (plist-get lib :env) process-environment))))

(tlaplus-define-parser
 'sany
 :tool 'sany
 :documentation "SANY from the Java TLA+ tools.")

(tlaplus-define-parser
 'tla-rs
 :tool 'tla-rs
 ;; Its SANY-compatible report goes to stderr; stdout has the XML tree.
 ;; The tool is chosen by the first argument, so -I must follow it.
 :arguments (lambda (file library-args)
              (append '("tla2sany.xml.XMLExporter") library-args (list file)))
 :library (tlaplus-library-flag "-I")
 :stream 'stderr
 :documentation "tla-rs's SANY emulation (through its XML exporter).")

;;;; PlusCal translators

(cl-defstruct (tlaplus-translator (:constructor tlaplus-translator--create)
                                  (:copier nil))
  "A PlusCal translator; see `tlaplus-define-translator'."
  name tool arguments documentation)

(defvar tlaplus-translators nil
  "Registered PlusCal translators, an alist of (NAME . `tlaplus-translator').")

(cl-defun tlaplus-define-translator (name &key tool (arguments #'identity) documentation)
  "Register the PlusCal translator NAME (a symbol) and return NAME.
TOOL is its key in `tlaplus-tool-programs'.  ARGUMENTS is called with
the arguments of the Java translator (`pcal.trans': options, then the
file) and returns the tool's arguments.  The tool must translate in
place, report errors and exit as `pcal.trans' does.  DOCUMENTATION
describes it."
  (unless (and tool (symbolp tool)) (error "Translator %s needs a :tool" name))
  (setf (alist-get name tlaplus-translators)
        (tlaplus-translator--create :name name :tool tool :arguments arguments
                                    :documentation documentation))
  name)

(defun tlaplus--registered-translator-p (value)
  "Return non-nil if VALUE names a registered PlusCal translator."
  (and (symbolp value) (assq value tlaplus-translators) t))

(defcustom tlaplus-pcal-translator 'pcal
  "The PlusCal translator, a name registered with `tlaplus-define-translator'."
  :group 'tlaplus
  :type '(symbol :tag "Translator")
  :safe #'tlaplus--registered-translator-p)

(defun tlaplus-translator-get (&optional name)
  "Return the translator NAME, by default `tlaplus-pcal-translator'."
  (let ((name (or name tlaplus-pcal-translator)))
    (or (alist-get name tlaplus-translators)
        (user-error "Unknown PlusCal translator: %S (see `tlaplus-translators')" name))))

(defun tlaplus-translator-command (translator args)
  "Return the command running TRANSLATOR with pcal.trans arguments ARGS."
  (apply #'tlaplus-tool-command (tlaplus-translator-tool translator)
         (funcall (tlaplus-translator-arguments translator) args)))

(tlaplus-define-translator
 'pcal
 :tool 'pcal
 :documentation "pcal.trans from the Java TLA+ tools.")

(tlaplus-define-translator
 'everystate
 :tool 'everystate
 :arguments (lambda (args) (cons "pcal" args))
 :documentation "everystate's translator (follows pcal.trans 1.12; experimental).")

(provide 'tlaplus-backend)
;;; tlaplus-backend.el ends here
