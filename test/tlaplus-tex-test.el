;;; tlaplus-tex-test.el --- Tests for tlaplus-tex  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-tex)

(ert-deftest tlaplus-tex-test-extract-style ()
  (should (equal (tlaplus-tex--extract-style
                  "\\documentclass{article}\n\\usepackage{color}\n\\usepackage{latexsym}\n\\newcommand{\\defeq}{x}\n\\begin{document}\nbody\n")
                 "\\usepackage{latexsym}\n\\newcommand{\\defeq}{x}\n"))
  (should-error (tlaplus-tex--extract-style "no style here") :type 'tlaplus-tex-error))

(ert-deftest tlaplus-tex-test-environment ()
  (tlaplus-test-with-temp-dir dir
    (let ((tlaplus-tex-style-file (expand-file-name "tlatex.sty" dir))
          (process-environment '("TEXINPUTS=/other:" "HOME=/h")))
      (should (equal (car (tlaplus-tex-environment))
                     (concat "TEXINPUTS=" (directory-file-name dir) path-separator
                             "/other:"))))))

(ert-deftest tlaplus-tex-test-kinds ()
  (should (equal (tlaplus-tex--environment-name nil) "tla"))
  (should (equal (tlaplus-tex--environment-name 'pcal) "pcal"))
  (should-error (tlaplus-tex--environment-name 'nope)))

(ert-deftest tlaplus-tex-test-generated-style ()
  (skip-unless (tlaplus-test-tex-available-p))
  (tlaplus-test-with-tex-cache
    (let ((style (tlaplus-tex-style-file)))
      (should (string-prefix-p (file-name-as-directory cache) style))
      (with-temp-buffer
        (insert-file-contents style)
        (should (search-forward "\\newcommand{\\defeq}" nil t))
        (should (search-forward "\\newenvironment{tlatex}" nil t))))))

(ert-deftest tlaplus-tex-test-typeset ()
  (skip-unless (tlaplus-test-tex-available-p))
  (tlaplus-test-with-tex-cache
    (let ((latex (tlaplus-tex-typeset "Next == /\\ x < 3\n        /\\ x' = x + 1")))
      (should (string-prefix-p "\\begin{tlatex}" latex))
      (should (string-suffix-p "\\end{tlatex}" latex))
      (should (string-search "\\defeq" latex))
      (should (string-search "\\land" latex)))
    ;; PlusCal (C syntax) through the pcal environment.
    (should (string-search "\\p@while"
                           (tlaplus-tex-typeset "while (x < 3) { x := x + 1 }" 'pcal)))))

(ert-deftest tlaplus-tex-test-render ()
  (skip-unless (tlaplus-test-tex-available-p t))
  (tlaplus-test-with-tex-cache
    (tlaplus-test-with-temp-dir out
      (let ((svg (tlaplus-tex-render "Init == x = 0" (expand-file-name "i.svg" out)))
            (pdf (tlaplus-tex-render "Init == x = 0" (expand-file-name "i.pdf" out))))
        (should (with-temp-buffer (insert-file-contents svg) (search-forward "<svg" nil t)))
        (should (with-temp-buffer (insert-file-contents-literally pdf)
                                  (looking-at-p "%PDF")))
        (should-error (tlaplus-tex-render "x" (expand-file-name "i.png" out))
                      :type 'user-error)))))

(ert-deftest tlaplus-tex-test-buffer-pdf ()
  (skip-unless (tlaplus-test-tex-available-p))
  (tlaplus-test-with-tex-cache
    (tlaplus-test-with-temp-dir out
      (let ((before (directory-files tlaplus-test-fixtures))
            (buf (find-file-noselect (tlaplus-test-fixture "Counter.tla"))))
        (unwind-protect
            (with-current-buffer buf
              (let ((pdf (tlaplus-tex-buffer (expand-file-name "Counter.pdf" out))))
                (should (with-temp-buffer (insert-file-contents-literally pdf)
                                          (looking-at-p "%PDF")))))
          (kill-buffer buf))
        ;; TLATeX's scratch files stay out of the spec's directory.
        (should (equal (directory-files tlaplus-test-fixtures) before))))))

(ert-deftest tlaplus-tex-test-process-file ()
  (skip-unless (tlaplus-test-tex-available-p))
  (tlaplus-test-with-tex-cache
    (tlaplus-test-with-temp-dir dir
      (let ((tex (expand-file-name "paper.tex" dir)))
        (write-region "\\documentclass{article}\n\\usepackage{tlatex}\n\\begin{document}\n\\begin{tla}\nInit == x = 0\n\\end{tla}\n\\end{document}\n"
                      nil tex)
        (tlaplus-tex-process-file tex)
        ;; Again: the typeset block is replaced, not duplicated.
        (tlaplus-tex-process-file tex)
        (with-temp-buffer
          (insert-file-contents tex)
          (should (= (how-many "\\\\begin{tlatex}" (point-min) (point-max)) 1))
          (should (search-forward "\\defeq" nil t)))
        (should (equal (directory-files dir nil "\\`[^.]") '("paper.tex")))))))

(provide 'tlaplus-tex-test)
;;; tlaplus-tex-test.el ends here
