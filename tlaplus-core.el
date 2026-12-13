;;; tlaplus-core.el --- Shared configuration and tool resolution for tlaplus  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Jacob Vallejo

;; Author: Jacob Vallejo <jake@jahkeup.com>
;; URL: https://github.com/jahkeup/tlaplus-el

;; This file is not part of GNU Emacs.

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Customization group, locating and invoking the TLA+ tools (installed
;; programs, tla2tools.jar or `nix shell') and project helpers shared by
;; the rest of the tlaplus package.

;;; Code:

(require 'cl-lib)
(require 'project)

(defgroup tlaplus nil
  "Support for the TLA+ specification language and its tools."
  :group 'languages
  :prefix "tlaplus-"
  :link '(url-link "https://github.com/jahkeup/tlaplus-el"))

(defconst tlaplus-version "0.1.0"
  "Version of the tlaplus package.")

;;;; Tool resolution

(defcustom tlaplus-tools-jar nil
  "Path to tla2tools.jar, or nil to use `tlaplus-tool-programs'.
When set, every tool is run as `tlaplus-java-program' with the jar on
the class path, which takes precedence over installed programs."
  :type '(choice (const :tag "Use installed programs" nil) file))

(defcustom tlaplus-java-program "java"
  "Java executable used with `tlaplus-tools-jar'."
  :type 'string)

(defcustom tlaplus-java-options '("-XX:+UseParallelGC")
  "Extra JVM options used with `tlaplus-tools-jar'."
  :type '(repeat string))

(defcustom tlaplus-tool-programs
  '((tlc   "tlc"     "tlc2.TLC")
    (sany  "tlasany" "tla2sany.SANY")
    (pcal  "pcal"    "pcal.trans")
    (tex   "tlatex"  "tla2tex.TLA")
    (repl  "tlarepl" "tlc2.REPL")
    ;; Only a class: nixpkgs installs no wrapper for TLATeX's LaTeX mode.
    (tex-embed nil "tla2tex.TeX")
    ;; Alternative implementations (see `tlaplus-checkers').
    (tla-rs "tla-rs" nil)
    (everystate "everystate" nil)
    (apalache "apalache-mc" nil))
  "TLA+ tools as (TOOL PROGRAM JAVA-CLASS).
PROGRAM is the executable searched for on the variable `exec-path'; the defaults
match the wrappers installed by the nixpkgs `tlaplus18' package.
JAVA-CLASS is the entry point used with `tlaplus-tools-jar'; it is nil
for tools that are not part of tla2tools.jar, which are only run as
PROGRAM or through `tlaplus-nix-tool-installables'.  PROGRAM is nil for
classes without a wrapper; they run with `tlaplus-tools-jar' or with the
Java and jar named by an installed wrapper (see
`tlaplus-wrapper-java-command')."
  :type '(repeat (list (symbol :tag "Tool")
                       (choice (const :tag "No wrapper" nil)
                               (string :tag "Program"))
                       (choice (const :tag "Not in tla2tools.jar" nil)
                               (string :tag "Java class")))))

(defcustom tlaplus-use-nix 'auto
  "Whether to run the TLA+ tools through `nix shell'.
nil means never, `auto' means only when a tool cannot be found
otherwise, and t means always.  The tools are taken from
`tlaplus-nix-installable'."
  :type '(choice (const :tag "Never" nil)
                 (const :tag "When the tools are missing" auto)
                 (const :tag "Always" t))
  ;; Only values that cannot redirect the tools elsewhere are safe.
  :safe (lambda (v) (memq v '(nil auto))))

(defcustom tlaplus-nix-program "nix"
  "The Nix executable."
  :type 'string)

(defcustom tlaplus-nix-installable "nixpkgs#tlaplus18"
  "Flake installable providing the TLA+ tools for `tlaplus-use-nix'.
A project can pin its own toolchain, for example with \".#tlaplus\" in
its .dir-locals.el, or use \"github:jahkeup/tlaplus-el#tlaplus\".
That runs code from the installable, so Emacs asks before accepting a
file-local value."
  :type 'string)

(defcustom tlaplus-nix-tool-installables nil
  "Flake installables for tools that are not part of tla2tools.jar.
An alist of (TOOL . INSTALLABLE), used like `tlaplus-nix-installable'
for the tools of `tlaplus-tool-programs' without a Java class, e.g.
\='((tla-rs . \"github:jahkeup/tlaplus-el#tla-rs\"))."
  :type '(alist :key-type symbol :value-type string))

(defcustom tlaplus-library-path nil
  "Extra directories searched for TLA+ modules (the TLA-Library path).
Useful for the CommunityModules or a project-wide module directory.
Relative entries are resolved against the project root."
  :type '(repeat directory)
  :safe (lambda (v) (and (listp v) (cl-every #'stringp v))))

(define-error 'tlaplus-tool-missing "TLA+ tool not found")

;;;; Settings and environment carried between buffers

;; Tools are often run from buffers other than the one a command was
;; given in: run buffers, hidden output buffers, temporary buffers.
;; Packages such as envrc and buffer-env make `process-environment' and
;; `exec-path' buffer-local, and .dir-locals.el makes the tlaplus
;; options buffer-local, so a plain `with-current-buffer' loses them.

(defun tlaplus--local-settings ()
  "Return the current buffer's settings, to carry to other buffers.
An alist of the buffer-local values of `process-environment', the
variable `exec-path' and the tlaplus user options."
  (cl-loop for (var . val) in (buffer-local-variables)
           when (or (memq var '(process-environment exec-path))
                    (and (string-prefix-p "tlaplus-" (symbol-name var))
                         (custom-variable-p var)))
           collect (cons var val)))

(defun tlaplus--apply-settings (settings)
  "Make SETTINGS, from `tlaplus--local-settings', local to this buffer."
  (pcase-dolist (`(,var . ,val) settings)
    (set (make-local-variable var) val)))

(defmacro tlaplus--with-environment (buffer &rest body)
  "Evaluate BODY in BUFFER with the caller's process environment.
Like `with-current-buffer', except that `process-environment' and the
variable `exec-path' keep the values they have where this is called, even when
those are buffer-local there."
  (declare (indent 1) (debug t))
  (let ((env (make-symbol "env")) (path (make-symbol "path")))
    `(let ((,env process-environment) (,path exec-path))
       (with-current-buffer ,buffer
         (let ((process-environment ,env) (exec-path ,path))
           ,@body)))))

(defmacro tlaplus--with-temp-buffer (&rest body)
  "Like `with-temp-buffer', with the caller's process environment for BODY.
See `tlaplus--with-environment'."
  (declare (indent 0) (debug t))
  (let ((buffer (make-symbol "buffer")))
    `(let ((,buffer (generate-new-buffer " *temp*" t)))
       (unwind-protect
           (tlaplus--with-environment ,buffer ,@body)
         (and (buffer-name ,buffer) (kill-buffer ,buffer))))))

(defun tlaplus--tool-spec (tool)
  "Return the (PROGRAM CLASS) entry for TOOL or signal an error."
  (or (alist-get tool tlaplus-tool-programs)
      (error "Unknown TLA+ tool: %S" tool)))

(defun tlaplus--nix-command (program installable)
  "Return the command prefix running PROGRAM from INSTALLABLE via `nix shell'."
  (list tlaplus-nix-program
        "--extra-experimental-features" "nix-command flakes"
        "shell" installable "--command" program))

(defun tlaplus--nix-installable (tool class)
  "Return the installable providing TOOL, whose Java class is CLASS."
  (if class
      tlaplus-nix-installable
    (alist-get tool tlaplus-nix-tool-installables)))

(defun tlaplus--tools-jar ()
  "Return `tlaplus-tools-jar' as an absolute name on the current host.
A relative name is resolved against the project root; on a remote
`default-directory' a local absolute name refers to the remote host."
  (let* ((jar (expand-file-name tlaplus-tools-jar (tlaplus-project-root)))
         (remote (file-remote-p default-directory)))
    (if (and remote (not (file-remote-p jar)))
        (concat remote jar)
      jar)))

(defconst tlaplus--wrapper-re
  (rx "exec" (+ blank) (? "\"") (group (+ (not (in "\" \n")))) (? "\"")
      (group (*? nonl)) (+ blank) "-cp" (+ blank)
      (group (+ (not (in " \n"))) ".jar") (+ blank)
      (+ (in "A-Za-z0-9_.")) (+ blank) "\"$@\"")
  "Regexp matching the exec line of a tla2tools wrapper script.
Groups: 1 the Java executable, 2 JVM options, 3 the jar.")

(defun tlaplus--parse-wrapper (file)
  "Return (JAVA OPTION... \"-cp\" JAR) from the wrapper script FILE, or nil."
  (ignore-errors
    (with-temp-buffer
      (insert-file-contents file nil 0 4096)
      (goto-char (point-min))
      (when (re-search-forward tlaplus--wrapper-re nil t)
        (let* ((java (match-string 1))
               (jar (match-string 3))
               ;; `split-string' changes the match data, so it comes last.
               (options (split-string (match-string 2) "[ \t]+" t)))
          (and (file-exists-p (concat (file-remote-p default-directory) jar))
               `(,java ,@options "-cp" ,jar)))))))

(defun tlaplus-wrapper-java-command ()
  "Return the Java command line of an installed tla2tools wrapper, or nil.
The wrappers of nixpkgs' tlaplus18 (tlc, tlasany, ...) are scripts that
run Java with tla2tools.jar; their Java and jar run classes for which no
wrapper is installed.  The result lacks the class to run."
  (cl-loop for (_tool program class) in tlaplus-tool-programs
           for path = (and program class (executable-find program t))
           thereis (and path (tlaplus--parse-wrapper
                              (concat (file-remote-p default-directory) path)))))

(defun tlaplus-tool-command (tool &rest args)
  "Return the command line (a list) running TLA+ TOOL with ARGS.
TOOL is a key of `tlaplus-tool-programs', such as `tlc' or `sany'.
Signal `tlaplus-tool-missing' when it cannot be located."
  (pcase-let* ((`(,program ,class) (tlaplus--tool-spec tool))
               (installable (tlaplus--nix-installable tool class)))
    (append
     (cond
      ((and class tlaplus-tools-jar (not (eq tlaplus-use-nix t)))
       (let ((jar (tlaplus--tools-jar)))
         (unless (file-readable-p jar)
           (signal 'tlaplus-tool-missing (list jar)))
         `(,tlaplus-java-program ,@tlaplus-java-options
           "-cp" ,(file-local-name jar) ,class)))
      ((and program (not (eq tlaplus-use-nix t)) (executable-find program t))
       (list program))
      ((and (null program) class (not (eq tlaplus-use-nix t))
            (tlaplus-wrapper-java-command))
       (append (tlaplus-wrapper-java-command) (list class)))
      ((and program tlaplus-use-nix installable (executable-find tlaplus-nix-program))
       (tlaplus--nix-command program installable))
      (t (signal 'tlaplus-tool-missing
                 (list (or program class) (if class
                                   "set `tlaplus-tools-jar' or install the tools"
                                 "install it or see `tlaplus-nix-tool-installables'")))))
     args)))

(defun tlaplus-tool-available-p (tool)
  "Return non-nil if TLA+ TOOL can be run."
  (condition-case nil (and (tlaplus-tool-command tool) t)
    (tlaplus-tool-missing nil)))

(defun tlaplus-project-root (&optional directory)
  "Return the root of the project containing DIRECTORY.
Falls back to DIRECTORY (default: `default-directory')."
  (let ((dir (or directory default-directory)))
    (expand-file-name
     (or (when-let* ((pr (project-current nil dir)))
           (project-root pr))
         dir))))

(defun tlaplus--library-directories (&optional directory)
  "Return `tlaplus-library-path' expanded relative to DIRECTORY's project."
  (let ((root (tlaplus-project-root directory)))
    (mapcar (lambda (d) (directory-file-name (expand-file-name d root)))
            tlaplus-library-path)))

(defun tlaplus-java-library-environment (dirs)
  "Return environment entries passing module DIRS to the Java TLA+ tools.
The TLA-Library property is set through JAVA_TOOL_OPTIONS, so it applies
to wrapper scripts, plain jars and Nix alike.  Return nil without DIRS."
  (when dirs
    (let ((prop (concat "-DTLA-Library="
                        (mapconcat #'file-local-name dirs path-separator)))
          (old (getenv "JAVA_TOOL_OPTIONS")))
      (list (concat "JAVA_TOOL_OPTIONS="
                    (if (and old (not (string-empty-p old)))
                        (concat old " " prop)
                      prop))))))

(defun tlaplus-process-environment (&optional directory extra-dirs)
  "Return `process-environment' adjusted for running the Java TLA+ tools.
The module directories are EXTRA-DIRS plus `tlaplus-library-path'
\(relative to DIRECTORY's project); see
`tlaplus-java-library-environment'."
  (append (tlaplus-java-library-environment
           (append extra-dirs (tlaplus--library-directories directory)))
          process-environment))

(provide 'tlaplus-core)
;;; tlaplus-core.el ends here
