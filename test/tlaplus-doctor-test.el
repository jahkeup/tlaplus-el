;;; tlaplus-doctor-test.el --- Tests for tlaplus-doctor  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-doctor)

(defun tlaplus-doctor-test--statuses (findings section)
  "Return the (NAME . STATUS) of FINDINGS in SECTION."
  (mapcar (lambda (f) (cons (tlaplus-doctor-finding-name f) (tlaplus-doctor-finding-status f)))
          (seq-filter (lambda (f) (equal (tlaplus-doctor-finding-section f) section))
                      findings)))

(defmacro tlaplus-doctor-test-with-fake (script &rest body)
  "Run BODY with a stand-in checker `fake' running the shell SCRIPT.
The script sees the configuration file as $CFG (empty if none)."
  (declare (indent 1) (debug t))
  `(tlaplus-test-with-temp-dir dir
     (let ((file (expand-file-name "fake-tlc" dir)))
       (write-region (concat "#!/bin/sh\nCFG=\nwhile [ $# -gt 1 ]; do [ \"$1\" = -config ] && CFG=\"$2\"; shift; done\n"
                             ,script)
                     nil file)
       (set-file-modes file #o755))
     (let ((exec-path (cons dir exec-path))
           (tlaplus-use-nix nil)
           (tlaplus-tools-jar nil)
           (tlaplus-checkers (copy-alist tlaplus-checkers))
           (tlaplus-tool-programs (cons '(fake "fake-tlc" nil) tlaplus-tool-programs))
           (tlaplus-doctor--findings nil))
       (tlaplus-define-checker 'fake :tool 'fake :metadir nil)
       ,@body)))

(defconst tlaplus-doctor-test--pass-output
  "TLC2 Version 2.18\nModel checking completed. No error has been found.\n3 states generated, 3 distinct states found, 0 states left on queue.\n"
  "Output of a passing TLC run.")

(ert-deftest tlaplus-doctor-test-catches-undetected-violations ()
  ;; An implementation that reports every model as passing.
  (tlaplus-doctor-test-with-fake
      (format "printf '%%s' %s\nexit 0\n"
              (shell-quote-argument tlaplus-doctor-test--pass-output))
    (should-not (tlaplus-doctor-checker 'fake))
    (let ((s (tlaplus-doctor-test--statuses tlaplus-doctor--findings "Checker fake")))
      (should (eq (alist-get "a holding model passes" s nil nil #'equal) 'ok))
      (should (eq (alist-get "a violation is detected and named" s nil nil #'equal) 'fail)))))

(ert-deftest tlaplus-doctor-test-wrong-state-counts ()
  (tlaplus-doctor-test-with-fake
      "printf 'Model checking completed. No error has been found.\\n7 states generated, 7 distinct states found\\n'\nexit 0\n"
    (should-not (tlaplus-doctor-checker 'fake))
    (should (eq (alist-get "state counts"
                           (tlaplus-doctor-test--statuses tlaplus-doctor--findings "Checker fake")
                           nil nil #'equal)
                'fail))))

(ert-deftest tlaplus-doctor-test-unfamiliar-messages-warn ()
  ;; Right exit status, but a message the package can't name.
  (tlaplus-doctor-test-with-fake
      (format "case \"$CFG\" in *Fail*) echo 'Error: something odd'; exit 12;; esac\nprintf '%%s' %s\nexit 0\n"
              (shell-quote-argument tlaplus-doctor-test--pass-output))
    (tlaplus-doctor-checker 'fake)
    (let ((s (tlaplus-doctor-test--statuses tlaplus-doctor--findings "Checker fake")))
      (should (eq (alist-get "a violation is detected and named" s nil nil #'equal) 'warn))
      (should (eq (alist-get "counterexamples are navigable" s nil nil #'equal) 'warn)))))

(ert-deftest tlaplus-doctor-test-selected-but-missing ()
  (let ((exec-path nil) (tlaplus-use-nix nil) (tlaplus-tools-jar nil)
        (tlaplus-checker 'tlc) (tlaplus-parser 'sany) (tlaplus-pcal-translator 'pcal))
    (cl-letf (((symbol-function 'tlaplus-doctor-tlatex) #'ignore)
              ((symbol-function 'tlaplus-doctor-apalache-types) #'ignore))
      (let ((findings (tlaplus-doctor-run)))
        (should (eq (alist-get "installed" (tlaplus-doctor-test--statuses findings "Checker tlc")
                               nil nil #'equal)
                    'fail))
        (should (eq (alist-get "installed" (tlaplus-doctor-test--statuses findings "Checker tla-rs")
                               nil nil #'equal)
                    'skip))
        (let ((report (tlaplus-doctor-format findings)))
          (should (string-match-p "\\`TLA\\+ doctor: [0-9]+ failures" report))
          (should (string-match-p "FAIL   installed: selected but not found: install tlc" report)))))))

(ert-deftest tlaplus-doctor-test-errors-in-probes-are-failures ()
  (let ((tlaplus-doctor--findings nil))
    (tlaplus-doctor--check "S" "boom" (error "Kaboom"))
    (should (equal (tlaplus-doctor-test--statuses tlaplus-doctor--findings "S")
                   '(("boom" . fail))))))

(ert-deftest tlaplus-doctor-test-versions ()
  (should (equal (tlaplus-doctor--version "x\nTLC2 Version 2.18 of Day (rev: 5)\n")
                 "TLC2 Version 2.18 of Day (rev: 5)"))
  (should (equal (tlaplus-doctor--version "# APALACHE version: 0.63.0 | build") "APALACHE version: 0.63.0"))
  (should-not (tlaplus-doctor--version "nothing")))

(ert-deftest tlaplus-doctor-test-real-tools ()
  (skip-unless (tlaplus-test-tools-available-p))
  (tlaplus-test-with-tex-cache
    (let ((tlaplus-checker 'tlc) (tlaplus-parser 'sany) (tlaplus-pcal-translator 'pcal)
          (tlaplus-use-nix nil))
      (let ((findings (tlaplus-doctor-run)))
        (dolist (section '("Checker tlc" "Parser sany" "PlusCal translator pcal"))
          (let ((s (tlaplus-doctor-test--statuses findings section)))
            (should s)
            (should (cl-every (lambda (x) (memq (cdr x) '(ok info))) s))))
        ;; Whatever else is installed works too.
        (should-not (seq-find (lambda (f) (eq (tlaplus-doctor-finding-status f) 'fail))
                              findings))))))

(provide 'tlaplus-doctor-test)
;;; tlaplus-doctor-test.el ends here
