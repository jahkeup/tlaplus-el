;;; tlaplus-doctor.el --- Check that the TLA+ tools work with this package  -*- lexical-binding: t; -*-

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

;; `tlaplus-doctor' checks the installation the package will actually
;; use, from the current buffer's directory (so .dir-locals.el settings
;; such as `tlaplus-checker' apply).  It does not stop at finding the
;; programs: each checker, parser and translator is run on small probe
;; specs through the same code paths as real use, and the results are
;; held to what the package relies on, i.e. that passing and violating
;; models are classified correctly, violation messages are understood,
;; module directories reach the tool, error traces point into the spec,
;; and parse and translation errors are located.  TLATeX and Apalache
;; are probed the same way.
;;
;; The selected checker, parser and translator must work (failures are
;; errors); other implementations that are installed are probed too,
;; so choosing them with C-u works; those not installed are listed.
;;
;; `tlaplus-doctor-batch' prints the report and exits non-zero on
;; failures, for scripts and CI: run Emacs with the arguments
;; "--batch -l tlaplus -f tlaplus-doctor-batch" (or `make doctor').

;;; Code:

(require 'tlaplus-core)
(require 'tlaplus-backend)
(require 'tlaplus-tlc)
(require 'tlaplus-mode)
(require 'tlaplus-flymake)
(require 'tlaplus-pcal)

(declare-function tlaplus-tex-style-file "tlaplus-tex")
(declare-function tlaplus-tex-typeset "tlaplus-tex")
(declare-function tlaplus-tex-render "tlaplus-tex")
(declare-function tlaplus-apalache-parse-typecheck "tlaplus-apalache")
(declare-function treesit-ready-p "treesit.c")
(defvar tlaplus-tex-latex-command)
(defvar tlaplus-tex-pdflatex-command)
(defvar tlaplus-tex-dvisvgm-program)

(cl-defstruct (tlaplus-doctor-finding (:constructor tlaplus-doctor-finding-create)
                                      (:copier nil))
  "The outcome of one check.
STATUS is `ok', `warn' (works with a limitation), `fail' (the package
will not work as documented), `skip' (not installed, optional) or
`info'."
  section name status summary detail)

(defvar tlaplus-doctor--findings nil
  "Findings of the running check, most recent first.")

;;;; Probe specs

(defconst tlaplus-doctor--probe
  "---- MODULE DoctorProbe ----
EXTENDS Naturals
VARIABLE
  \\* @type: Int;
  x
Init == x = 0
Next == x < 2 /\\ x' = x + 1
Spec == Init /\\ [][Next]_x
TypeOK == x \\in 0..2
Small == x < 2
====
"
  "A spec with 3 states; TypeOK holds and Small is violated at x = 2.
Annotated so Apalache accepts it; TLC ignores the comments.")

(defconst tlaplus-doctor--probe-pass-cfg
  "SPECIFICATION Spec\nINVARIANT TypeOK\nCHECK_DEADLOCK FALSE\n"
  "A model of the probe that holds.")

(defconst tlaplus-doctor--probe-fail-cfg
  "SPECIFICATION Spec\nINVARIANT Small\nCHECK_DEADLOCK FALSE\n"
  "A model of the probe that violates Small.")

(defconst tlaplus-doctor--library-module
  "---- MODULE DoctorLib ----\nEXTENDS Naturals\nLimit == 2\n====\n"
  "A module found only through the module path.")

(defconst tlaplus-doctor--library-user
  "---- MODULE DoctorUse ----
EXTENDS DoctorLib
VARIABLE
  \\* @type: Int;
  x
Init == x = 0
Next == x < Limit /\\ x' = x + 1
Spec == Init /\\ [][Next]_x
InRange == x \\in 0..Limit
====
"
  "A spec extending `tlaplus-doctor--library-module'.")

(defconst tlaplus-doctor--semantic-error
  "---- MODULE DoctorBad ----\nEXTENDS Naturals\nFoo == y + 1\n====\n"
  "A module with an unknown operator at line 3, column 8.")

(defconst tlaplus-doctor--pluscal
  "---- MODULE DoctorAlgo ----
EXTENDS Naturals
(* --algorithm DoctorAlgo
variables x = 0;
begin
  Inc: x := x + 1;
end algorithm; *)
\\* BEGIN TRANSLATION
\\* END TRANSLATION
====
"
  "A PlusCal algorithm to translate.")

(defconst tlaplus-doctor--type-error
  "---- MODULE DoctorTypes ----
EXTENDS Naturals
VARIABLE
  \\* @type: Int;
  x
Init == x = 0
Next == x' = x + TRUE
====
"
  "A module with a type error at line 7 for Apalache.")

;;;; Running checks

(defmacro tlaplus-doctor--with-dir (var &rest body)
  "Run BODY with VAR bound to a fresh temporary directory."
  (declare (indent 1) (debug t))
  `(let ((,var (file-name-as-directory (make-nearby-temp-file "tlaplus-doctor-" t))))
     (unwind-protect (progn ,@body)
       (delete-directory ,var t))))

(defun tlaplus-doctor--write (dir name text)
  "Write TEXT to NAME in DIR and return the file."
  (let ((file (expand-file-name name dir)))
    (make-directory (file-name-directory file) t)
    (write-region text nil file nil 'silent)
    file))

(defun tlaplus-doctor--record (section name status summary &optional detail)
  "Record a finding and return STATUS.
SECTION, NAME, STATUS, SUMMARY and DETAIL are the fields of a
`tlaplus-doctor-finding'."
  (push (tlaplus-doctor-finding-create :section section :name name :status status
                                       :summary summary :detail detail)
        tlaplus-doctor--findings)
  (unless noninteractive
    (message "tlaplus-doctor: %s %s" section name))
  status)

(defmacro tlaplus-doctor--check (section name &rest body)
  "Run BODY as the check NAME of SECTION.
BODY returns (STATUS SUMMARY [DETAIL]); an error is a failure."
  (declare (indent 2) (debug t))
  `(condition-case err
       (apply #'tlaplus-doctor--record ,section ,name (progn ,@body))
     (error (tlaplus-doctor--record ,section ,name 'fail
                                    (error-message-string err)))))

(defun tlaplus-doctor--tool-source (tool)
  "Describe where TOOL comes from, or nil when it is missing."
  (condition-case nil
      (let ((cmd (tlaplus-tool-command tool)))
        (cond ((equal (car cmd) tlaplus-nix-program)
               (format "via nix %s %s" (nth 3 cmd) (nth 4 cmd)))
              ((member "-cp" cmd)
               (format "%s with %s" (car cmd) (nth (1+ (cl-position "-cp" cmd :test #'equal)) cmd)))
              (t (or (executable-find (car cmd) t) (car cmd)))))
    (tlaplus-tool-missing nil)))

(defun tlaplus-doctor--installed-p (tool)
  "Return non-nil if TOOL can run without fetching it through Nix."
  (let ((tlaplus-use-nix nil))
    (tlaplus-tool-available-p tool)))

(defun tlaplus-doctor--version (output)
  "Return the tool version announced in OUTPUT, or nil."
  (when (string-match (rx (or (seq "TLC2 Version " (+ (not (in "\n"))))
                              (seq "SANY2 Version " (+ (not (in " \n"))))
                              (seq "pcal.trans Version " (+ (not (in " \n"))))
                              (seq "APALACHE version: " (+ (not (in " \n"))))))
                      output)
    (string-trim (match-string 0 output))))

;;;; Checkers

(defun tlaplus-doctor--run (checker spec cfg &optional library)
  "Check SPEC with CFG using CHECKER; return (RESULT . OUTPUT).
LIBRARY is a module directory to add."
  (let ((tlaplus-library-path (if library (list library) tlaplus-library-path)))
    (let ((result (tlaplus-tlc-run-sync
                   ;; Each checker's own default arguments.
                   (tlaplus-model-create :spec spec :config cfg)
                   (tlaplus-checker-name checker))))
      (cons result (with-current-buffer " *tlaplus-output*" (buffer-string))))))

(defun tlaplus-doctor--trace-located-p (output dir)
  "Return non-nil if a trace state in OUTPUT resolves to DoctorProbe.tla in DIR."
  (with-temp-buffer
    (setq default-directory dir)
    (insert output)
    (tlaplus-tlc-mode)
    (compilation--ensure-parse (point-max))
    (goto-char (point-min))
    (let (found)
      (while (and (not found) (re-search-forward "^State [0-9]+: <" nil t))
        (when-let* ((msg (get-text-property (match-beginning 0) 'compilation-message))
                    (loc (compilation--message->loc msg)))
          (setq found (equal (car (compilation--file-struct->file-spec
                                   (compilation--loc->file-struct loc)))
                             "DoctorProbe"))))
      found)))

(defun tlaplus-doctor-checker (name)
  "Probe the checker NAME; record findings and return non-nil if it works."
  (let* ((checker (tlaplus-checker-get name))
         (section (format "Checker %s" name))
         (ok t))
    (tlaplus-doctor--with-dir dir
      (let* ((spec (tlaplus-doctor--write dir "DoctorProbe.tla" tlaplus-doctor--probe))
             (pass (tlaplus-doctor--run checker spec
                                        (tlaplus-doctor--write dir "Pass.cfg"
                                                               tlaplus-doctor--probe-pass-cfg))))
        (tlaplus-doctor--check section "runs"
          (list 'info (format "%s (%s)" (or (tlaplus-doctor--version (cdr pass)) "version unknown")
                              (tlaplus-doctor--tool-source (tlaplus-checker-tool checker)))))
        (unless (eq 'ok (tlaplus-doctor--check section "a holding model passes"
                          (let ((r (car pass)))
                            (if (eq (tlaplus-result-status r) 'pass)
                                (list 'ok (or (and (tlaplus-result-distinct r)
                                                   (format "%d distinct states"
                                                           (tlaplus-result-distinct r)))
                                              (tlaplus-result-message r) "pass"))
                              (list 'fail (format "classified %s (exit %s): %s"
                                                  (tlaplus-result-status r)
                                                  (tlaplus-result-exit-code r)
                                                  (tlaplus-result-message r))
                                    (cdr pass))))))
          (setq ok nil))
        (when (and (car pass) (tlaplus-result-distinct (car pass))
                   (not (eql (tlaplus-result-distinct (car pass)) 3)))
          (setq ok nil)
          (tlaplus-doctor--record section "state counts" 'fail
                                  (format "%d distinct states, TLC finds 3"
                                          (tlaplus-result-distinct (car pass)))))
        (let ((fail (tlaplus-doctor--run checker spec
                                         (tlaplus-doctor--write dir "Fail.cfg"
                                                                tlaplus-doctor--probe-fail-cfg))))
          (unless (eq 'ok (tlaplus-doctor--check section "a violation is detected and named"
                            (let ((r (car fail)))
                              (cond
                               ((not (eq (tlaplus-result-status r) 'fail))
                                (list 'fail (format "classified %s (exit %s), not a violation"
                                                    (tlaplus-result-status r)
                                                    (tlaplus-result-exit-code r))
                                      (cdr fail)))
                               ((not (string-match-p "Invariant Small is violated"
                                                     (or (tlaplus-result-message r) "")))
                                (list 'warn (format "message not understood: %s"
                                                    (tlaplus-result-message r))))
                               (t (list 'ok (tlaplus-result-message r)))))))
            (setq ok nil))
          (tlaplus-doctor--check section "counterexamples are navigable"
            (cond
             ((tlaplus-doctor--trace-located-p (cdr fail) dir)
              (list 'ok "next-error reaches the spec from trace states"))
             ((string-search "MODULE counterexample" (cdr fail))
              (list 'ok "counterexample shown in the run buffer"))
             (t (list 'warn "no trace locations found in the output"
                      (cdr fail))))))
        (let* ((lib (file-name-directory
                     (tlaplus-doctor--write dir "lib/DoctorLib.tla"
                                            tlaplus-doctor--library-module)))
               (user (tlaplus-doctor--write dir "DoctorUse.tla" tlaplus-doctor--library-user))
               (cfg (tlaplus-doctor--write dir "DoctorUse.cfg"
                                           "SPECIFICATION Spec\nINVARIANT InRange\nCHECK_DEADLOCK FALSE\n"))
               (r (tlaplus-doctor--run checker user cfg (directory-file-name lib))))
          (unless (eq 'ok (tlaplus-doctor--check section "modules on tlaplus-library-path are found"
                            (if (eq (tlaplus-result-status (car r)) 'pass)
                                (list 'ok "library module resolved")
                              (list 'fail (format "%s" (tlaplus-result-message (car r)))
                                    (cdr r)))))
            (setq ok nil)))))
    ok))

;;;; Parsers

(defun tlaplus-doctor-parser (name)
  "Probe the parser NAME; record findings and return non-nil if it works."
  (let ((parser (tlaplus-parser-get name))
        (section (format "Parser %s" name))
        (ok t))
    (tlaplus-doctor--with-dir dir
      (let* ((bad (tlaplus-doctor--write dir "DoctorBad.tla" tlaplus-doctor--semantic-error))
             (out (cdr (tlaplus-parser-run-sync parser bad)))
             (diags (tlaplus-flymake-parse out "DoctorBad")))
        (tlaplus-doctor--check section "runs"
          (list 'info (format "%s (%s)" (or (tlaplus-doctor--version out) "version unknown")
                              (tlaplus-doctor--tool-source (tlaplus-parser-tool parser)))))
        (unless (eq 'ok (tlaplus-doctor--check section "errors are reported where they are"
                          (let ((d (car diags)))
                            (if (and d (eql (plist-get d :line) 3) (eql (plist-get d :col) 8))
                                (list 'ok (plist-get d :message))
                              (list 'fail "the report could not be read as SANY's" out)))))
          (setq ok nil))
        (let* ((good (tlaplus-doctor--write dir "DoctorProbe.tla" tlaplus-doctor--probe))
               (out (cdr (tlaplus-parser-run-sync parser good))))
          (unless (eq 'ok (tlaplus-doctor--check section "valid modules are accepted"
                            (if (null (tlaplus-flymake-parse out "DoctorProbe"))
                                (list 'ok "no diagnostics")
                              (list 'fail "diagnostics for a valid module" out))))
            (setq ok nil)))))
    ok))

;;;; Translators

(defun tlaplus-doctor-translator (name)
  "Probe the PlusCal translator NAME; record findings, return non-nil if it works."
  (let ((section (format "PlusCal translator %s" name))
        (ok t))
    (tlaplus-doctor--with-dir dir
      (let* ((file (tlaplus-doctor--write dir "DoctorAlgo.tla" tlaplus-doctor--pluscal))
             (default-directory dir)
             (cmd (tlaplus-pcal-command file name))
             (out nil)
             (code (tlaplus--with-temp-buffer
                     (setq default-directory dir)
                     (prog1 (apply #'process-file (car cmd) nil t nil (cdr cmd))
                       (setq out (buffer-string)))))
             (text (with-temp-buffer (insert-file-contents file) (buffer-string))))
        (tlaplus-doctor--check section "runs"
          (list 'info (format "%s (%s)" (or (tlaplus-doctor--version out) "version unknown")
                              (tlaplus-doctor--tool-source
                               (tlaplus-translator-tool (tlaplus-translator-get name))))))
        (unless (eq 'ok (tlaplus-doctor--check section "algorithms are translated in place"
                          (if (and (eql code 0) (string-match-p "^Next == " text))
                              (list 'ok "translation written")
                            (list 'fail (format "exit %s, no translation" code) out))))
          (setq ok nil))
        (write-region (replace-regexp-in-string "x := x \\+ 1;" "x := ;" tlaplus-doctor--pluscal)
                      nil file nil 'silent)
        (let* ((out (tlaplus--with-temp-buffer
                      (setq default-directory dir)
                      (apply #'process-file (car cmd) nil t nil (cdr cmd))
                      (buffer-string)))
               (err (tlaplus-pcal-parse-error out)))
          (unless (eq 'ok (tlaplus-doctor--check section "errors are located"
                            (if (nth 1 err)
                                (list 'ok (format "line %s: %s" (nth 1 err) (car err)))
                              (list 'fail "translation errors could not be read" out))))
            (setq ok nil)))))
    ok))

;;;; TLATeX, Apalache, Emacs

(defun tlaplus-doctor-tlatex ()
  "Probe TLATeX typesetting; record findings."
  (require 'tlaplus-tex)
  (let ((section "TLATeX"))
    (if (not (tlaplus-tool-available-p 'tex))
        (tlaplus-doctor--record section "tlatex" 'skip "not installed (typesetting unavailable)")
      (tlaplus-doctor--check section "tlatex"
        (list 'info (tlaplus-doctor--tool-source 'tex)))
      (if (not (executable-find tlaplus-tex-latex-command))
          (tlaplus-doctor--record section "LaTeX" 'fail
                                  (format "%s not found; TLATeX needs a TeX installation"
                                          tlaplus-tex-latex-command))
        (tlaplus-doctor--check section "style (tlatex.sty)"
          (list 'ok (tlaplus-tex-style-file)))
        (tlaplus-doctor--check section "fragments are typeset"
          (if (string-search "\\defeq" (tlaplus-tex-typeset "Init == x = 0"))
              (list 'ok "tla environments typeset")
            (list 'fail "unexpected TLATeX output")))
        (tlaplus-doctor--check section "PDF"
          (if (executable-find tlaplus-tex-pdflatex-command)
              (list 'ok tlaplus-tex-pdflatex-command)
            (list 'warn (format "%s not found: no PDF output" tlaplus-tex-pdflatex-command))))
        (tlaplus-doctor--check section "SVG images"
          (if (not (executable-find tlaplus-tex-dvisvgm-program))
              (list 'warn "dvisvgm not found: no SVG images for HTML export")
            (tlaplus-doctor--with-dir dir
              (tlaplus-tex-render "Init == x = 0" (expand-file-name "probe.svg" dir))
              (list 'ok "rendered"))))))))

(defun tlaplus-doctor-apalache-types ()
  "Probe Apalache's type checking; record findings."
  (require 'tlaplus-apalache)
  (let ((section "Apalache type checking"))
    (if (not (tlaplus-tool-available-p 'apalache))
        (tlaplus-doctor--record section "apalache-mc" 'skip
                                "not installed (type checking, inductive invariants unavailable)")
      (tlaplus-doctor--with-dir dir
        (let* ((file (tlaplus-doctor--write dir "DoctorTypes.tla" tlaplus-doctor--type-error))
               (default-directory dir)
               (out (tlaplus--with-temp-buffer
                      (setq default-directory dir)
                      (apply #'process-file
                             (car (tlaplus-tool-command 'apalache)) nil t nil
                             (append (cdr (tlaplus-tool-command 'apalache "typecheck"))
                                     (list (concat "--out-dir="
                                                   (file-local-name
                                                    (expand-file-name "out" dir)))
                                           (file-local-name file))))
                      (buffer-string))))
          (tlaplus-doctor--check section "type errors are located"
            (let ((d (with-temp-buffer
                       (insert tlaplus-doctor--type-error)
                       (tlaplus-mode)
                       (car (tlaplus-apalache-parse-typecheck out "DoctorTypes"
                                                              (current-buffer))))))
              (if (eql (plist-get d :line) 7)
                  (list 'ok (plist-get d :message))
                (list 'fail "Apalache's type errors could not be read" out)))))))))

(defun tlaplus-doctor-emacs ()
  "Record findings about Emacs and optional integrations."
  (let ((section "Emacs"))
    (tlaplus-doctor--record section "version" 'info emacs-version)
    (tlaplus-doctor--record section "tree-sitter grammar"
                            (if (and (fboundp 'treesit-ready-p) (treesit-ready-p 'tlaplus t))
                                'ok 'skip)
                            (if (and (fboundp 'treesit-ready-p) (treesit-ready-p 'tlaplus t))
                                "tlaplus-ts-mode available"
                              "not installed (M-x treesit-install-language-grammar RET tlaplus)"))
    (tlaplus-doctor--record section "AUCTeX" (if (locate-library "tex") 'ok 'skip)
                            (if (locate-library "tex") "TLATeX documents supported"
                              "not installed (optional)"))
    (tlaplus-doctor--record section "Nix" 'info
                            (format "tlaplus-use-nix %s (nix %s), nix %s"
                                    tlaplus-use-nix tlaplus-nix-subcommand
                                    (if (executable-find tlaplus-nix-program t)
                                        "found" "not found")))))

;;;; Driver

(defun tlaplus-doctor-run ()
  "Run every check and return the findings, in order."
  (let ((tlaplus-doctor--findings nil))
    (tlaplus-doctor-emacs)
    (cl-flet ((probe (kind selected names tool-of fn)
                (dolist (name names)
                  (let* ((tool (funcall tool-of name))
                         (section (format "%s %s" kind name))
                         (selected-p (eq name selected)))
                    (cond
                     ;; The selected tool may come through Nix, as in real use.
                     ((if selected-p
                          (tlaplus-tool-available-p tool)
                        (tlaplus-doctor--installed-p tool))
                      (condition-case err
                          (funcall fn name)
                        (error (tlaplus-doctor--record section "probe" 'fail
                                                       (error-message-string err)))))
                     (selected-p
                      (tlaplus-doctor--record
                       section "installed" 'fail
                       (format "selected but not found: install %s, set %s, or allow %s"
                               (or (car (alist-get tool tlaplus-tool-programs)) tool)
                               (if (nth 1 (alist-get tool tlaplus-tool-programs))
                                   "`tlaplus-tools-jar'"
                                 "`tlaplus-tool-programs'")
                               "`tlaplus-use-nix'")))
                     (t (tlaplus-doctor--record section "installed" 'skip
                                                "not installed")))))))
      (probe "Checker" tlaplus-checker
             (cons tlaplus-checker (remq tlaplus-checker (reverse (tlaplus-checker-names))))
             (lambda (n) (tlaplus-checker-tool (tlaplus-checker-get n)))
             #'tlaplus-doctor-checker)
      (probe "Parser" tlaplus-parser
             (cons tlaplus-parser (remq tlaplus-parser (reverse (mapcar #'car tlaplus-parsers))))
             (lambda (n) (tlaplus-parser-tool (tlaplus-parser-get n)))
             #'tlaplus-doctor-parser)
      (probe "PlusCal translator" tlaplus-pcal-translator
             (cons tlaplus-pcal-translator
                   (remq tlaplus-pcal-translator (reverse (mapcar #'car tlaplus-translators))))
             (lambda (n) (tlaplus-translator-tool (tlaplus-translator-get n)))
             #'tlaplus-doctor-translator))
    (tlaplus-doctor-tlatex)
    (tlaplus-doctor-apalache-types)
    (nreverse tlaplus-doctor--findings)))

(defun tlaplus-doctor-format (findings)
  "Return FINDINGS as report text."
  (let ((section nil) (lines nil))
    (dolist (f findings)
      (unless (equal section (tlaplus-doctor-finding-section f))
        (setq section (tlaplus-doctor-finding-section f))
        (push (format "\n* %s" section) lines))
      (push (format "  %-6s %s: %s"
                    (pcase (tlaplus-doctor-finding-status f)
                      ('ok "ok") ('warn "WARN") ('fail "FAIL") ('skip "skip") (_ "info"))
                    (tlaplus-doctor-finding-name f)
                    (tlaplus-doctor-finding-summary f))
            lines)
      (when (and (eq (tlaplus-doctor-finding-status f) 'fail)
                 (tlaplus-doctor-finding-detail f))
        (push (concat "         | "
                      (replace-regexp-in-string
                       "\n" "\n         | "
                       (string-trim (truncate-string-to-width
                                     (tlaplus-doctor-finding-detail f) 1500 nil nil "..."))))
              lines)))
    (let ((failures (seq-count (lambda (f) (eq (tlaplus-doctor-finding-status f) 'fail))
                               findings))
          (warnings (seq-count (lambda (f) (eq (tlaplus-doctor-finding-status f) 'warn))
                               findings)))
      (concat (format "TLA+ doctor: %s (checker %s, parser %s, translator %s) in %s\n"
                      (cond ((> failures 0) (format "%d failure%s" failures
                                                    (if (= failures 1) "" "s")))
                            ((> warnings 0) (format "OK with %d warning%s" warnings
                                                    (if (= warnings 1) "" "s")))
                            (t "OK"))
                      tlaplus-checker tlaplus-parser tlaplus-pcal-translator
                      (abbreviate-file-name default-directory))
              (string-join (nreverse lines) "\n")
              "\n"))))

(defvar tlaplus-doctor-font-lock-keywords
  '(("^  \\(ok\\) " 1 'tlaplus-pass-face)
    ("^  \\(FAIL\\) " 1 'tlaplus-fail-face)
    ("^  \\(WARN\\) " 1 'warning)
    ("^  \\(skip\\|info\\) " 1 'shadow)
    ("^\\* .*" . 'outline-1))
  "Font-lock keywords for `tlaplus-doctor-mode'.")

(define-derived-mode tlaplus-doctor-mode special-mode "TLA+ doctor"
  "Mode for the report of `tlaplus-doctor'."
  (setq-local font-lock-defaults '(tlaplus-doctor-font-lock-keywords t))
  (setq-local outline-regexp "\\* "))

;;;###autoload
(defun tlaplus-doctor ()
  "Check that the TLA+ tools are installed and work with this package.
Probes the checkers, parsers, PlusCal translators, TLATeX and Apalache
on small specs, from the current buffer's directory, and shows the
report.  Return non-nil if nothing failed."
  (interactive)
  (let* ((dir default-directory)
         (findings (tlaplus-doctor-run))
         (text (let ((default-directory dir)) (tlaplus-doctor-format findings))))
    (with-current-buffer (get-buffer-create "*tlaplus-doctor*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert text))
      (tlaplus-doctor-mode)
      (setq default-directory dir)
      (goto-char (point-min))
      (when (called-interactively-p 'any) (pop-to-buffer (current-buffer))))
    (message "%s" (car (split-string text "\n")))
    (not (seq-find (lambda (f) (eq (tlaplus-doctor-finding-status f) 'fail)) findings))))

;;;###autoload
(defun tlaplus-doctor-batch ()
  "Print the `tlaplus-doctor' report and exit non-zero if anything failed.
For scripts and CI, run Emacs with \"--batch -l tlaplus -f
tlaplus-doctor-batch\"."
  (let ((findings (tlaplus-doctor-run)))
    (princ (tlaplus-doctor-format findings))
    (kill-emacs (if (seq-find (lambda (f) (eq (tlaplus-doctor-finding-status f) 'fail))
                              findings)
                    1 0))))

(provide 'tlaplus-doctor)
;;; tlaplus-doctor.el ends here
