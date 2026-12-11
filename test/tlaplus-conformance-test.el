;;; tlaplus-conformance-test.el --- Checkers and parsers against TLA+ 1.8  -*- lexical-binding: t; -*-

;;; Commentary:

;; The behaviour of TLC and SANY from the TLA+ 1.8 tools is the contract
;; every registered implementation must meet: the same verdict class,
;; exit status, first error message and state counts on the same .tla and
;; .cfg inputs, module directories honoured, and traces and parse errors
;; that the package can navigate.  One ERT test is generated per checker
;; (or parser) and case, named tlaplus-conformance/CHECKER/CASE, and is
;; skipped when that implementation is not installed.
;;
;; Run just these with `make conformance'.

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-backend)
(require 'tlaplus-tlc)
(require 'tlaplus-mode)
(require 'tlaplus-flymake)

(defconst tlaplus-conformance-checkers '(tlc tla-rs)
  "Checkers held to the TLA+ 1.8 contract.")

(defconst tlaplus-conformance-parsers '(sany tla-rs)
  "Parsers held to SANY's reporting.")

(defconst tlaplus-conformance-dir (tlaplus-test-fixture "conformance")
  "Fixtures for the conformance cases.")

(defconst tlaplus-conformance-cases
  ;; (NAME SPEC CONFIG STATUS EXIT MESSAGE-REGEXP DISTINCT LIBRARY)
  ;; recorded from TLC 1.8 (tlaplus18); paths relative to the fixtures.
  '((pass      "../Counter.tla" "../Counter.cfg" pass  0   nil 4)
    (invariant "../Small.tla"   "../Broken.cfg"  fail  12
               "\\`Invariant Small is violated\\.\\'")
    (deadlock  "../Counter.tla" "Deadlock.cfg"   fail  11 "\\`Deadlock reached\\.\\'")
    ;; TLC 1.8 says "Temporal properties were violated."; later TLC
    ;; builds (and tla-rs) name the property.  Either identifies it.
    (liveness  "Live.tla"       "Live.cfg"       fail  13
               "\\`Temporal propert\\(?:ies were\\|y Reaches3 was\\) violated\\.\\'")
    (assert    "Asserts.tla"    "Asserts.cfg"    fail  14
               "first argument of Assert evaluated to FALSE.*\"x reached 2\"")
    (parse     "BadSyntax.tla"  "BadSyntax.cfg"  error 150)
    (config    "../Counter.tla" "BadConfig.cfg"  error 151 "NoSuchInvariant")
    (library   "UsesLib.tla"    "UsesLib.cfg"    pass  0   nil 3 ("lib")))
  "Expected results of each conformance case.")

(defconst tlaplus-conformance-known-divergences
  '(((tla-rs . config)
     . "tla-rs 0.3.0 exits 75 (evaluation failed) for an undefined invariant in the configuration; TLC 1.8 exits 151, as tla-rs documents")
    ((parser-tla-rs . parse-error)
     . "tla-rs 0.3.0 reports \"syntax error at line 1, column 1\" for an unclosed parenthesis; SANY reports Encountered \"====\" at line 6, column 1"))
  "Known differences from TLA+ 1.8, as ((IMPLEMENTATION . CASE) . REASON).
Their tests are expected to fail, so a fix upstream shows up as an
unexpected pass and the entry can be removed.  The result is still
classified correctly by the package; only exact conformance differs.")

(defun tlaplus-conformance--expected (implementation case)
  "Return the ERT expected result for CASE of IMPLEMENTATION."
  (if (assoc (cons implementation case) tlaplus-conformance-known-divergences)
      :failed
    :passed))

(defun tlaplus-conformance--required ()
  "Return the tools that must be present, from TLAPLUS_CONFORMANCE_REQUIRE.
The variable holds tool names separated by spaces, e.g. \"tlc tla-rs\"."
  (mapcar #'intern (split-string (or (getenv "TLAPLUS_CONFORMANCE_REQUIRE") ""))))

(defun tlaplus-conformance--available-p (tool)
  "Return non-nil if TOOL can be run without fetching it.
A missing tool named in TLAPLUS_CONFORMANCE_REQUIRE fails the test
instead of skipping it, so CI cannot pass by not testing."
  (let ((tlaplus-use-nix nil))
    (or (tlaplus-tool-available-p tool)
        (and (memq tool (tlaplus-conformance--required))
             (ert-fail (list "Required tool is not installed" tool))))))

(defun tlaplus-conformance--run (checker case)
  "Check conformance CASE with CHECKER."
  (pcase-let ((`(,_ ,spec ,config ,status ,exit ,message ,distinct ,library) case))
    (unless (tlaplus-conformance--available-p (tlaplus-checker-tool
                                               (tlaplus-checker-get checker)))
      (ert-skip (format "%s is not installed" checker)))
    (let* ((tlaplus-use-nix nil)
           (tlaplus-library-path (mapcar (lambda (d) (expand-file-name d tlaplus-conformance-dir))
                                         library))
           (model (tlaplus-model-create
                   :spec (expand-file-name spec tlaplus-conformance-dir)
                   :config (expand-file-name config tlaplus-conformance-dir)
                   :arguments '("-workers" "1")))
           (result (tlaplus-tlc-run-sync model checker))
           (output (with-current-buffer " *tlaplus-output*" (buffer-string))))
      (ert-info (output :prefix "output: ")
        (should (eq (tlaplus-result-status result) status))
        (should (eql (tlaplus-result-exit-code result) exit))
        (when message
          (should (string-match-p message (or (tlaplus-result-message result) ""))))
        (when distinct
          (should (eql (tlaplus-result-distinct result) distinct))))
      output)))

(defmacro tlaplus-conformance--define-checker-tests ()
  "Define a test for every checker and case."
  `(progn
     ,@(cl-loop
        for checker in tlaplus-conformance-checkers
        append (cl-loop
                for case in tlaplus-conformance-cases
                collect
                `(ert-deftest ,(intern (format "tlaplus-conformance/%s/%s" checker (car case))) ()
                   ,(format "%s agrees with TLC 1.8 on the %s case." checker (car case))
                   :tags '(tlaplus-conformance)
                   :expected-result ,(tlaplus-conformance--expected checker (car case))
                   (tlaplus-conformance--run ',checker ',case))))))

(tlaplus-conformance--define-checker-tests)

;; Error traces must stay navigable: the states of a counterexample name
;; locations that `tlaplus-tlc-mode' resolves to the spec.
(defmacro tlaplus-conformance--define-trace-tests ()
  "Define a trace navigation test for every checker."
  `(progn
     ,@(cl-loop
        for checker in tlaplus-conformance-checkers
        collect
        `(ert-deftest ,(intern (format "tlaplus-conformance/%s/trace-locations" checker)) ()
           ,(format "%s's error traces point into the spec." checker)
           :tags '(tlaplus-conformance)
           (let ((output (tlaplus-conformance--run
                          ',checker (assq 'invariant tlaplus-conformance-cases)))
                 (next-line (with-temp-buffer
                              (insert-file-contents (tlaplus-test-fixture "Counter.tla"))
                              (search-forward "Next ==")
                              (line-number-at-pos))))
             (with-temp-buffer
               (setq default-directory (file-name-as-directory tlaplus-test-fixtures))
               (insert output)
               (tlaplus-tlc-mode)
               (compilation--ensure-parse (point-max))
               (goto-char (point-min))
               (let (locs)
                 (while (re-search-forward "^State [0-9]+: <Next" nil t)
                   (let* ((msg (get-text-property (match-beginning 0) 'compilation-message))
                          (loc (and msg (compilation--message->loc msg))))
                     (when loc
                       (push (cons (car (compilation--file-struct->file-spec
                                         (compilation--loc->file-struct loc)))
                                   (compilation--loc->line loc))
                             locs))))
                 (should locs)
                 (should (cl-every (lambda (l) (equal l (cons "Counter" next-line)))
                                   locs)))))))))

(tlaplus-conformance--define-trace-tests)

;;;; Parsers

(defun tlaplus-conformance--parse (parser file)
  "Return the Flymake diagnostics PARSER reports for fixture FILE."
  (unless (tlaplus-conformance--available-p (tlaplus-parser-tool
                                             (tlaplus-parser-get parser)))
    (ert-skip (format "%s is not installed" parser)))
  (let ((tlaplus-parser parser)
        (tlaplus-use-nix nil)
        (buf (find-file-noselect (expand-file-name file tlaplus-conformance-dir)))
        (reported :none))
    (unwind-protect
        (with-current-buffer buf
          (tlaplus-flymake (lambda (d &rest _) (setq reported d)))
          (with-timeout (60 (error "%s did not report" parser))
            (while (eq reported :none) (accept-process-output nil 0.05)))
          (mapcar (lambda (d)
                    (list (flymake-diagnostic-type d)
                          (line-number-at-pos (flymake-diagnostic-beg d))
                          (buffer-substring-no-properties (flymake-diagnostic-beg d)
                                                          (flymake-diagnostic-end d))
                          (flymake-diagnostic-text d)))
                  reported))
      (kill-buffer buf))))

(defmacro tlaplus-conformance--define-parser-tests ()
  "Define the parser tests for every parser."
  `(progn
     ,@(cl-loop
        for parser in tlaplus-conformance-parsers
        append
        (list
         `(ert-deftest ,(intern (format "tlaplus-conformance/parser-%s/semantic-error" parser)) ()
            ,(format "%s reports an unknown operator as SANY does." parser)
            :tags '(tlaplus-conformance)
            (should (equal (tlaplus-conformance--parse ',parser "Unknown.tla")
                           '((:error 3 "y" "Unknown operator: `y'.")))))
         `(ert-deftest ,(intern (format "tlaplus-conformance/parser-%s/parse-error" parser)) ()
            ,(format "%s reports a syntax error where SANY does." parser)
            :tags '(tlaplus-conformance)
            :expected-result ,(tlaplus-conformance--expected
                               (intern (format "parser-%s" parser)) 'parse-error)
            (let ((diags (tlaplus-conformance--parse ',parser "BadSyntax.tla")))
              (should (= (length diags) 1))
              (should (eq (nth 0 (car diags)) :error))
              (should (= (nth 1 (car diags)) 6))
              (should (string-prefix-p "Encountered \"====\"" (nth 3 (car diags))))))
         `(ert-deftest ,(intern (format "tlaplus-conformance/parser-%s/clean" parser)) ()
            ,(format "%s accepts a valid module." parser)
            :tags '(tlaplus-conformance)
            (should (null (tlaplus-conformance--parse ',parser "Live.tla"))))))))

(tlaplus-conformance--define-parser-tests)

(provide 'tlaplus-conformance-test)
;;; tlaplus-conformance-test.el ends here
