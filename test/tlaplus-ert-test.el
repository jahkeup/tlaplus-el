;;; tlaplus-ert-test.el --- Tests for tlaplus-ert  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-ert)

;; Models declared through the bridge are ordinary ERT tests (skipped
;; when TLC is not installed).
(tlaplus-ert-deftest tlaplus-ert-test-counter-model
  :spec "fixtures/Counter.tla" :config "fixtures/Counter.cfg"
  :tags (slow))

(tlaplus-ert-deftest tlaplus-ert-test-broken-model-is-caught
  :config "fixtures/Broken.cfg" :expect fail
  :message "\\`Invariant Small is violated\\.\\'")

(tlaplus-ert-deftest tlaplus-ert-test-command-model
  :command "exit 0" :directory ".")

(ert-deftest tlaplus-ert-test-definition ()
  (let ((test (ert-get-test 'tlaplus-ert-test-counter-model)))
    (should (equal (ert-test-tags test) '(tlaplus slow)))
    (should (string-match-p ":spec \"fixtures/Counter.tla\""
                            (ert-test-documentation test)))))

(ert-deftest tlaplus-ert-test-unexpected-status-fails ()
  (let ((m (tlaplus-model-create :command "exit 2" :directory temporary-file-directory)))
    (should-error (tlaplus-ert-check m) :type 'ert-test-failed)
    (should (tlaplus-ert-check m 'fail "status 2"))
    (should-error (tlaplus-ert-check m 'fail "nope") :type 'ert-test-failed)))

(ert-deftest tlaplus-ert-test-define-suite ()
  (tlaplus-test-with-temp-dir root
    (copy-file (tlaplus-test-fixture "Counter.tla") (expand-file-name "Counter.tla" root))
    (copy-file (tlaplus-test-fixture "Counter.cfg") (expand-file-name "Counter.cfg" root))
    (let ((project-find-functions (list (lambda (_) (cons 'transient root))))
          (tlaplus-models nil))
      (unwind-protect
          (progn
            (should (equal (tlaplus-ert-define-suite root) '(tlaplus-suite/Counter)))
            (should (memq 'tlaplus-suite
                          (ert-test-tags (ert-get-test 'tlaplus-suite/Counter)))))
        (ert-delete-test 'tlaplus-suite/Counter)))))

(provide 'tlaplus-ert-test)
;;; tlaplus-ert-test.el ends here
