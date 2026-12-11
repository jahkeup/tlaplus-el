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
    (repl  "tlarepl" "tlc2.REPL"))
  "TLA+ tools as (TOOL PROGRAM JAVA-CLASS).
PROGRAM is the executable searched for on the variable `exec-path'; the defaults
match the wrappers installed by the nixpkgs `tlaplus18' package.
JAVA-CLASS is the entry point used with `tlaplus-tools-jar'."
  :type '(repeat (list (symbol :tag "Tool")
                       (string :tag "Program")
                       (string :tag "Java class"))))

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

(defcustom tlaplus-library-path nil
  "Extra directories searched for TLA+ modules (the TLA-Library path).
Useful for the CommunityModules or a project-wide module directory.
Relative entries are resolved against the project root."
  :type '(repeat directory)
  :safe (lambda (v) (and (listp v) (cl-every #'stringp v))))

(define-error 'tlaplus-tool-missing "TLA+ tool not found")

(defun tlaplus--tool-spec (tool)
  "Return the (PROGRAM CLASS) entry for TOOL or signal an error."
  (or (alist-get tool tlaplus-tool-programs)
      (error "Unknown TLA+ tool: %S" tool)))

(defun tlaplus--nix-command (program)
  "Return the command prefix running PROGRAM via `nix shell'."
  (list tlaplus-nix-program
        "--extra-experimental-features" "nix-command flakes"
        "shell" tlaplus-nix-installable "--command" program))

(defun tlaplus--tools-jar ()
  "Return `tlaplus-tools-jar' as an absolute name on the current host.
A relative name is resolved against the project root; on a remote
`default-directory' a local absolute name refers to the remote host."
  (let* ((jar (expand-file-name tlaplus-tools-jar (tlaplus-project-root)))
         (remote (file-remote-p default-directory)))
    (if (and remote (not (file-remote-p jar)))
        (concat remote jar)
      jar)))

(defun tlaplus-tool-command (tool &rest args)
  "Return the command line (a list) running TLA+ TOOL with ARGS.
TOOL is a key of `tlaplus-tool-programs', such as `tlc' or `sany'.
Signal `tlaplus-tool-missing' when it cannot be located."
  (pcase-let ((`(,program ,class) (tlaplus--tool-spec tool)))
    (append
     (cond
      ((and tlaplus-tools-jar (not (eq tlaplus-use-nix t)))
       (let ((jar (tlaplus--tools-jar)))
         (unless (file-readable-p jar)
           (signal 'tlaplus-tool-missing (list jar)))
         `(,tlaplus-java-program ,@tlaplus-java-options
           "-cp" ,(file-local-name jar) ,class)))
      ((and (not (eq tlaplus-use-nix t)) (executable-find program t))
       (list program))
      ((and tlaplus-use-nix (executable-find tlaplus-nix-program))
       (tlaplus--nix-command program))
      (t (signal 'tlaplus-tool-missing
                 (list program "set `tlaplus-tools-jar' or install the tools"))))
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

(defun tlaplus-process-environment (&optional directory extra-dirs)
  "Return `process-environment' adjusted for running the TLA+ tools.
The TLA-Library Java property is set to `tlaplus-library-path' (relative
to DIRECTORY's project) plus EXTRA-DIRS, through JAVA_TOOL_OPTIONS so it
applies to wrapper scripts, plain jars and Nix alike."
  (let ((dirs (append extra-dirs (tlaplus--library-directories directory))))
    (if (null dirs)
        process-environment
      (let* ((prop (concat "-DTLA-Library="
                           (mapconcat #'file-local-name dirs path-separator)))
             (old (getenv "JAVA_TOOL_OPTIONS")))
        (cons (concat "JAVA_TOOL_OPTIONS="
                      (if (and old (not (string-empty-p old)))
                          (concat old " " prop)
                        prop))
              process-environment)))))

(provide 'tlaplus-core)
;;; tlaplus-core.el ends here
