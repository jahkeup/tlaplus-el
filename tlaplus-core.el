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
    ;; Alternative implementations (see `tlaplus-checkers').
    (tla-rs "tla-rs" nil))
  "TLA+ tools as (TOOL PROGRAM JAVA-CLASS).
PROGRAM is the executable searched for on the variable `exec-path'; the defaults
match the wrappers installed by the nixpkgs `tlaplus18' package.
JAVA-CLASS is the entry point used with `tlaplus-tools-jar'; it is nil
for tools that are not part of tla2tools.jar, which are only run as
PROGRAM or through `tlaplus-nix-tool-installables'."
  :type '(repeat (list (symbol :tag "Tool")
                       (string :tag "Program")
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
      ((and (not (eq tlaplus-use-nix t)) (executable-find program t))
       (list program))
      ((and tlaplus-use-nix installable (executable-find tlaplus-nix-program))
       (tlaplus--nix-command program installable))
      (t (signal 'tlaplus-tool-missing
                 (list program (if class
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
