;;; tlaplus-flymake-test.el --- Tests for tlaplus-flymake  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-mode)
(require 'tlaplus-flymake)

(defun tlaplus-flymake-test--parse (name &optional module)
  "Parse the recorded SANY output NAME for MODULE (default NAME)."
  (tlaplus-flymake-parse
   (with-temp-buffer
     (insert-file-contents (tlaplus-test-fixture (format "sany/%s.txt" name)))
     (buffer-string))
   (or module name)))

(ert-deftest tlaplus-flymake-test-parse-error ()
  (should (equal (tlaplus-flymake-test--parse "Bad")
                 '((:type :error :module "Bad" :line 5 :col 1 :end-line 5 :end-col 1
                          :message "Encountered \"====\" at line 5, column 1 and token \"+\""
                          :file "/specs/Bad.tla")))))

(ert-deftest tlaplus-flymake-test-lexical-error ()
  (let ((d (car (tlaplus-flymake-test--parse "Lex"))))
    (should (equal (plist-get d :line) 2))
    (should (equal (plist-get d :col) 10))
    (should (string-prefix-p "Lexical error" (plist-get d :message)))))

(ert-deftest tlaplus-flymake-test-semantic-error ()
  (should (equal (tlaplus-flymake-test--parse "Sem")
                 '((:type :error :module "Sem" :line 3 :col 8 :end-line 3 :end-col 8
                          :message "Unknown operator: `y'." :file "/specs/Sem.tla")))))

(ert-deftest tlaplus-flymake-test-multiline-message ()
  (let ((d (car (tlaplus-flymake-test--parse "Warn"))))
    (should (equal (plist-get d :line) 5))
    (should (equal (plist-get d :col) 25))
    (should (string-match-p "conflicts with the one at line 5, col 11"
                            (plist-get d :message)))))

(ert-deftest tlaplus-flymake-test-missing-module ()
  (let ((d (car (tlaplus-flymake-test--parse "Miss"))))
    (should-not (plist-get d :line))
    (should (equal (plist-get d :search) "Nope"))))

(ert-deftest tlaplus-flymake-test-dependency-errors-are-deduplicated ()
  (let ((ds (tlaplus-flymake-test--parse "Dep")))
    (should (= (length ds) 1))
    (should (equal (plist-get (car ds) :module) "Sem"))
    (should (equal (plist-get (car ds) :file) "/specs/Sem.tla"))))

(ert-deftest tlaplus-flymake-test-diagnostics-placement ()
  (with-temp-buffer
    (insert "---- MODULE Dep ----\nEXTENDS Naturals,\n  Sem\nZ == y + 1\n====\n")
    (tlaplus-mode)
    (let* ((diags (tlaplus-flymake--diagnostics
                   (current-buffer)
                   (list (list :type :error :module "Dep" :line 4 :col 6
                               :end-line 4 :end-col 6 :message "Unknown operator: `y'.")
                         (list :type :error :module "Sem" :line 3 :col 8
                               :end-line 3 :end-col 8 :message "boom"
                               :file "/nonexistent/Sem.tla"))
                   "Dep"))
           (local (seq-filter (lambda (d) (eq (flymake-diagnostic-buffer d)
                                              (current-buffer)))
                              diags)))
      (should (= (length local) 2))
      (should (equal (buffer-substring (flymake-diagnostic-beg (nth 0 local))
                                       (flymake-diagnostic-end (nth 0 local)))
                     "y"))
      (should (equal (buffer-substring (flymake-diagnostic-beg (nth 1 local))
                                       (flymake-diagnostic-end (nth 1 local)))
                     "Sem"))
      (should (equal (flymake-diagnostic-text (nth 1 local))
                     "In module Sem: boom")))))

(ert-deftest tlaplus-flymake-test-missing-tools-leave-nothing-behind ()
  (let ((before (directory-files temporary-file-directory nil "\\`tlaplus-flymake-"))
        (tlaplus-tools-jar nil) (tlaplus-use-nix nil) (exec-path nil))
    (with-temp-buffer
      (insert "---- MODULE M ----\n====\n")
      (tlaplus-mode)
      (should-error (tlaplus-flymake #'ignore)))
    (should (equal (directory-files temporary-file-directory nil "\\`tlaplus-flymake-")
                   before))))

(ert-deftest tlaplus-flymake-test-relative-jar ()
  ;; The jar is resolved before switching to the temporary directory.
  (tlaplus-test-with-temp-dir dir
    (write-region "" nil (expand-file-name "tools.jar" dir))
    (let* ((project-find-functions (list (lambda (_) (cons 'transient dir))))
           (tlaplus-tools-jar "tools.jar")
           (tlaplus-java-program "true")
           (file (expand-file-name "M.tla" dir))
           (reported :none))
      (write-region "---- MODULE M ----\n====\n" nil file)
      (let ((buf (find-file-noselect file)))
        (unwind-protect
            (with-current-buffer buf
              (tlaplus-flymake (lambda (d &rest _) (setq reported d)))
              (with-timeout (10 (error "No report"))
                (while (eq reported :none) (accept-process-output nil 0.05)))
              (should (null reported)))
          (kill-buffer buf))))))

(ert-deftest tlaplus-flymake-test-real-sany ()
  (skip-unless (tlaplus-test-tools-available-p))
  (tlaplus-test-with-temp-dir dir
    ;; A sibling module must resolve through the TLA-Library path.
    (write-region "---- MODULE Lib ----\nOne == 1\n====\n" nil
                  (expand-file-name "Lib.tla" dir))
    (let ((file (expand-file-name "Use.tla" dir)))
      (write-region "---- MODULE Use ----\nEXTENDS Lib\nA == One\nB == nope\n====\n"
                    nil file)
      (let ((buf (find-file-noselect file))
            (reported :none))
        (unwind-protect
            (with-current-buffer buf
              (tlaplus-flymake (lambda (diags &rest _) (setq reported diags)))
              (with-timeout (60 (error "SANY did not report"))
                (while (eq reported :none) (accept-process-output nil 0.1)))
              (should (= (length reported) 1))
              (should (equal (flymake-diagnostic-text (car reported))
                             "Unknown operator: `nope'."))
              (should (equal (buffer-substring (flymake-diagnostic-beg (car reported))
                                               (flymake-diagnostic-end (car reported)))
                             "nope")))
          (kill-buffer buf))))))

(provide 'tlaplus-flymake-test)
;;; tlaplus-flymake-test.el ends here
