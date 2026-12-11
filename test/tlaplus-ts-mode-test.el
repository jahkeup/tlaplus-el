;;; tlaplus-ts-mode-test.el --- Tests for tlaplus-ts-mode  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-ts-mode)

(defun tlaplus-ts-mode-test--ready-p ()
  "Return non-nil if the tlaplus grammar is installed."
  (treesit-ready-p 'tlaplus t))

(defun tlaplus-ts-mode-test--face-at (text)
  "Return the face at the first case-sensitive occurrence of TEXT."
  (save-excursion
    (goto-char (point-min))
    (let ((case-fold-search nil)) (search-forward text))
    (get-text-property (match-beginning 0) 'face)))

(defmacro tlaplus-ts-mode-test-with-fixture (file &rest body)
  "Run BODY in a `tlaplus-ts-mode' buffer holding fixture FILE."
  (declare (indent 1) (debug t))
  `(with-temp-buffer
     (insert-file-contents (tlaplus-test-fixture ,file))
     (tlaplus-ts-mode)
     (font-lock-ensure)
     ,@body))

(ert-deftest tlaplus-ts-mode-test-font-lock ()
  (skip-unless (tlaplus-ts-mode-test--ready-p))
  (tlaplus-ts-mode-test-with-fixture "Counter.tla"
    (should (treesit-parser-list))
    (should (eq (tlaplus-ts-mode-test--face-at "MODULE") 'font-lock-keyword-face))
    (should (eq (tlaplus-ts-mode-test--face-at "Naturals") 'font-lock-type-face))
    (should (eq (tlaplus-ts-mode-test--face-at "Next ==") 'font-lock-function-name-face))
    (should (eq (tlaplus-ts-mode-test--face-at "Max\n") 'font-lock-variable-name-face))
    (should (eq (tlaplus-ts-mode-test--face-at "/\\") 'font-lock-operator-face))
    (should (eq (tlaplus-ts-mode-test--face-at "Holds") 'font-lock-comment-face))))

(ert-deftest tlaplus-ts-mode-test-pluscal ()
  (skip-unless (tlaplus-ts-mode-test--ready-p))
  (tlaplus-ts-mode-test-with-fixture "Euclid.tla"
    (should (eq (tlaplus-ts-mode-test--face-at "while") 'font-lock-keyword-face))
    (should (eq (tlaplus-ts-mode-test--face-at "Loop") 'font-lock-constant-face))
    (should (eq (tlaplus-ts-mode-test--face-at "algorithm Euclid") 'font-lock-keyword-face))
    (should (eq (tlaplus-ts-mode-test--face-at "BEGIN TRANSLATION")
                'font-lock-comment-face))))

(ert-deftest tlaplus-ts-mode-test-imenu-and-defuns ()
  (skip-unless (tlaplus-ts-mode-test--ready-p))
  (tlaplus-ts-mode-test-with-fixture "Counter.tla"
    (let ((index (funcall imenu-create-index-function)))
      (should (equal (mapcar #'car (cdr (assoc "Definitions" index)))
                     '("TypeOK" "Init" "Next" "Spec" "Bounded"))))
    (goto-char (point-min))
    (search-forward "x' = x + 1")
    (should (equal (treesit-defun-name (treesit-defun-at-point)) "Next"))))

(ert-deftest tlaplus-ts-mode-test-keeps-tlaplus-indentation ()
  (skip-unless (tlaplus-ts-mode-test--ready-p))
  (tlaplus-ts-mode-test-with-fixture "Counter.tla"
    (should (eq indent-line-function #'tlaplus-indent-line))
    (let ((before (buffer-string)))
      (indent-region (point-min) (point-max))
      (should (equal (buffer-string) before)))))

(ert-deftest tlaplus-ts-mode-test-derives-from-tlaplus-mode ()
  (with-temp-buffer
    (let ((treesit-extra-load-path nil)
          (warning-minimum-log-level :error))
      (cl-letf (((symbol-function 'treesit-ready-p) #'ignore))
        (tlaplus-ts-mode)))
    (should (derived-mode-p 'tlaplus-mode))
    (should (eq (key-binding (kbd "C-c C-c")) 'tlaplus-test-dwim))))

(provide 'tlaplus-ts-mode-test)
;;; tlaplus-ts-mode-test.el ends here
