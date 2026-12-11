;;; tlaplus-cfg-mode-test.el --- Tests for tlaplus-cfg-mode  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-cfg-mode)

(defconst tlaplus-cfg-test--model
  "\\* A model.
CONSTANTS
    N = 3
    Procs = {p1, p2}   (* model values *)
SPECIFICATION Spec
INVARIANTS TypeOK
    Safe \\* trailing
PROPERTY Live
CHECK_DEADLOCK FALSE
")

(ert-deftest tlaplus-cfg-test-sections ()
  (tlaplus-test-with-buffer #'tlaplus-cfg-mode tlaplus-cfg-test--model
    (let ((sections (tlaplus-cfg-sections)))
      (should (equal (mapcar #'car sections)
                     '(constants specification invariants properties
                                 check-deadlock)))
      (should (equal (nth 2 (assq 'constants sections))
                     "N = 3\n    Procs = {p1, p2}"))
      (should (equal (tlaplus-cfg-names sections 'invariants) '("TypeOK" "Safe")))
      (should (equal (tlaplus-cfg-assertions (current-buffer))
                     '((invariant . "TypeOK") (invariant . "Safe")
                       (property . "Live")))))))

(ert-deftest tlaplus-cfg-test-with-assertion ()
  (tlaplus-test-with-buffer #'tlaplus-cfg-mode tlaplus-cfg-test--model
    (let ((text (tlaplus-cfg-render
                 (tlaplus-cfg-with-assertion (tlaplus-cfg-sections)
                                             'invariant "Safe"))))
      (should (string-match-p "^SPECIFICATION Spec$" text))
      (should (string-match-p "^INVARIANT Safe\\'" text))
      (should-not (string-match-p "TypeOK\\|Live" text))
      (should (string-match-p "^CHECK_DEADLOCK FALSE$" text)))))

(ert-deftest tlaplus-cfg-test-parse-file ()
  (should (equal (tlaplus-cfg-assertions (tlaplus-test-fixture "Counter.cfg"))
                 '((invariant . "TypeOK") (invariant . "Bounded")))))

(ert-deftest tlaplus-cfg-test-spec-file ()
  (should (equal (tlaplus-cfg-spec-file (tlaplus-test-fixture "Counter.cfg"))
                 (tlaplus-test-fixture "Counter.tla")))
  ;; Declared through a comment.
  (should (equal (tlaplus-cfg-spec-file (tlaplus-test-fixture "Broken.cfg"))
                 (tlaplus-test-fixture "Counter.tla")))
  (tlaplus-test-with-temp-dir dir
    (let ((cfg (expand-file-name "Lonely.cfg" dir)))
      (write-region "INIT Init\n" nil cfg)
      (should-not (tlaplus-cfg-spec-file cfg)))))

(ert-deftest tlaplus-cfg-test-detection ()
  (tlaplus-test-with-temp-dir dir
    (cl-flet ((mode-for (name content)
                (let ((file (expand-file-name name dir)))
                  (write-region content nil file)
                  (let ((buf (find-file-noselect file)))
                    (prog1 (buffer-local-value 'major-mode buf)
                      (kill-buffer buf))))))
      (should (eq (mode-for "a.cfg" "\\* hi\n(* there *)\nSPECIFICATION Spec\n")
                  'tlaplus-cfg-mode))
      (should (eq (mode-for "b.cfg" "[section]\nkey = value\n") 'conf-unix-mode))
      (write-region "---- MODULE c ----\n====\n" nil (expand-file-name "c.tla" dir))
      (should (eq (mode-for "c.cfg" "") 'tlaplus-cfg-mode)))))

(ert-deftest tlaplus-cfg-test-font-lock ()
  (tlaplus-test-with-buffer #'tlaplus-cfg-mode tlaplus-cfg-test--model
    (cl-flet ((face (s) (save-excursion
                          (goto-char (point-min)) (search-forward s)
                          (get-text-property (match-beginning 0) 'face))))
      (should (eq (face "SPECIFICATION") 'font-lock-keyword-face))
      (should (eq (face "Spec\n") 'font-lock-function-name-face))
      (should (eq (face "Safe") 'font-lock-function-name-face))
      (should (eq (face "N =") 'font-lock-variable-name-face))
      (should (eq (face "FALSE") 'font-lock-constant-face))
      (should (eq (face "trailing") 'font-lock-comment-face)))))

(ert-deftest tlaplus-cfg-test-indent ()
  (tlaplus-test-with-buffer #'tlaplus-cfg-mode "INVARIANTS\nA\n   SPECIFICATION Spec\n"
    (indent-region (point-min) (point-max))
    (should (equal (buffer-string)
                   (format "INVARIANTS\n%sA\nSPECIFICATION Spec\n"
                           (make-string tlaplus-indent-offset ?\s))))))

(ert-deftest tlaplus-cfg-test-completion ()
  (let ((buf (find-file-noselect (tlaplus-test-fixture "Counter.cfg"))))
    (unwind-protect
        (with-current-buffer buf
          (should (eq major-mode 'tlaplus-cfg-mode))
          (goto-char (point-max))
          (insert "INVARIANT Bou")
          (pcase-let ((`(,_ ,_ ,table . ,_) (tlaplus-cfg-completion-at-point)))
            (should (equal (all-completions "Bou" table) '("Bounded")))))
      (with-current-buffer buf (set-buffer-modified-p nil))
      (kill-buffer buf))))

(provide 'tlaplus-cfg-mode-test)
;;; tlaplus-cfg-mode-test.el ends here
