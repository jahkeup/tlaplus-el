;;; tlaplus-auctex-test.el --- Tests for tlaplus-auctex  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-auctex)

(defvar TeX-parse-self)
(defvar LaTeX-mode-hook)
(defvar TeX-auto-save)
(declare-function TeX-update-style "tex" (&optional force))
(declare-function TeX-command "tex" (name file-fn &optional override-confirm))

(defun tlaplus-auctex-test--available-p ()
  "Return non-nil if AUCTeX can be loaded."
  (and (require 'tex nil t) (require 'latex nil t)))

(defmacro tlaplus-auctex-test-with-document (&rest body)
  "Run BODY visiting a LaTeX document that uses the tlatex package."
  (declare (indent 0) (debug t))
  `(tlaplus-test-with-temp-dir dir
     (let ((file (expand-file-name "paper.tex" dir))
           (TeX-parse-self t)
           (TeX-auto-save nil))
       (write-region "\\documentclass{article}\n\\usepackage{tlatex}\n\\begin{document}\n\\begin{tla}\nNext == /\\ x' = x + 1\n\\end{tla}\n\\end{document}\n"
                     nil file)
       (let ((buf (let ((LaTeX-mode-hook (list #'tlaplus-auctex-setup)))
                    (find-file-noselect file))))
         (unwind-protect
             (with-current-buffer buf
               (TeX-update-style t)
               ,@body)
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf))))))

(ert-deftest tlaplus-auctex-test-opt-in ()
  ;; Loading the package must not change how AUCTeX behaves.
  (should-not (and (boundp 'LaTeX-mode-hook)
                   (memq #'tlaplus-auctex-setup (default-value 'LaTeX-mode-hook)))))

(ert-deftest tlaplus-auctex-test-setup ()
  (skip-unless (tlaplus-auctex-test--available-p))
  (tlaplus-auctex-setup)
  (should (assoc "TLATeX" TeX-command-list))
  ;; Registering twice (every LaTeX buffer does) does not duplicate it.
  (tlaplus-auctex-setup)
  (should (= (seq-count (lambda (c) (equal (car c) "TLATeX")) TeX-command-list) 1)))

(ert-deftest tlaplus-auctex-test-style-hook ()
  (skip-unless (tlaplus-auctex-test--available-p))
  (tlaplus-auctex-test-with-document
    (should (derived-mode-p 'LaTeX-mode))
    (should (member "tlatex" (TeX-style-list)))
    (dolist (env '("tla" "pcal" "ppcal"))
      (should (member env LaTeX-verbatim-environments-local)))))

(ert-deftest tlaplus-auctex-test-tlatex-command ()
  (skip-unless (and (tlaplus-auctex-test--available-p) (tlaplus-test-tex-available-p)))
  (tlaplus-test-with-tex-cache
    (tlaplus-auctex-test-with-document
      (TeX-command "TLATeX" #'TeX-master-file)
      (goto-char (point-min))
      (should (search-forward "\\begin{tlatex}" nil t))
      (should (file-exists-p (expand-file-name "tlatex.sty")))
      ;; The document now builds with plain LaTeX.
      (should (eql 0 (call-process "pdflatex" nil nil nil
                                   "-interaction=nonstopmode" "paper.tex")))
      (should (file-exists-p (expand-file-name "paper.pdf"))))))

(provide 'tlaplus-auctex-test)
;;; tlaplus-auctex-test.el ends here
