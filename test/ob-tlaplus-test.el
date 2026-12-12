;;; ob-tlaplus-test.el --- Tests for ob-tlaplus  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'ob-tlaplus)
(require 'ox-latex)
(require 'ox-html)

(defconst ob-tlaplus-test--document
  "#+name: model
#+begin_src tlaplus-cfg
CONSTANT Max = 3
SPECIFICATION Spec
INVARIANTS TypeOK Small
CHECK_DEADLOCK FALSE
#+end_src

#+name: counter
#+begin_src tlaplus :cfg model
---- MODULE Counter ----
EXTENDS Naturals
CONSTANT Max
VARIABLE x
Init == x = 0
Next == x < Max /\\ x' = x + 1
Spec == Init /\\ [][Next]_x
TypeOK == x \\in 0..Max
Small == x < 2
====
#+end_src
"
  "An Org document with a model and a spec.")

(defmacro ob-tlaplus-test-with-org (extra &rest body)
  "Run BODY in an Org buffer visiting a file holding the test document.
EXTRA is appended to the document."
  (declare (indent 1) (debug t))
  `(tlaplus-test-with-temp-dir dir
     (let ((file (expand-file-name "doc.org" dir))
           (org-confirm-babel-evaluate nil))
       (write-region (concat ob-tlaplus-test--document ,extra) nil file)
       (let ((buf (find-file-noselect file)))
         (unwind-protect
             (with-current-buffer buf ,@body)
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf))))))

(defun ob-tlaplus-test--execute (marker)
  "Execute the block after the line containing MARKER and return its result."
  (goto-char (point-min))
  (search-forward marker)
  (forward-line 0)
  (unless (looking-at-p "#\\+begin_src") (forward-line 1))
  (org-babel-execute-src-block))

;;;; Units

(ert-deftest ob-tlaplus-test-lang-modes ()
  (should (eq (org-src-get-lang-mode "tla") 'tlaplus-mode))
  (should (eq (org-src-get-lang-mode "tlaplus") 'tlaplus-mode))
  (should (eq (org-src-get-lang-mode "tlaplus-cfg") 'tlaplus-cfg-mode))
  (should (fboundp 'org-babel-execute:tla)))

(ert-deftest ob-tlaplus-test-module-wrapping ()
  (let ((module "---- MODULE M ----\nA == 1\n====\n"))
    (should (equal (tlaplus-ob--module-source module nil) module))
    (should (equal (tlaplus-ob--module-name module '((:module . "X"))) "M"))
    (should (= (tlaplus-ob--wrapped-lines module nil) 0)))
  (should (equal (tlaplus-ob--module-source "A == 1" '((:module . "F") (:extends . "Naturals")))
                 "---- MODULE F ----\nEXTENDS Naturals\nA == 1\n====\n"))
  (should (equal (tlaplus-ob--module-name "A == 1" nil) "Spec"))
  (should (= (tlaplus-ob--wrapped-lines "A == 1" '((:extends . "TLC"))) 2)))

(ert-deftest ob-tlaplus-test-trace ()
  (let ((out (with-temp-buffer
               (insert-file-contents (tlaplus-test-fixture "output/invariant.txt"))
               (buffer-string))))
    (should (string-prefix-p "State 1: <Initial predicate>" (tlaplus-ob--trace out)))
    (should (string-suffix-p "x = 3" (tlaplus-ob--trace out)))
    (should-not (tlaplus-ob--trace "Model checking completed."))))

(ert-deftest ob-tlaplus-test-reports ()
  (let ((r (tlaplus-result-create :model (tlaplus-model-create :name "M")
                                  :status 'fail :message "Invariant I is violated."
                                  :distinct 7)))
    (should (equal (tlaplus-ob--report r "" 'summary) "FAIL M: Invariant I is violated."))
    (should (equal (tlaplus-ob--report r "" 'table)
                   '(("Model" "Status" "Distinct states" "Message") hline
                     ("M" "fail" 7 "Invariant I is violated."))))
    (should-error (tlaplus-ob--report r "" 'nope) :type 'user-error)))

(ert-deftest ob-tlaplus-test-vars-set-constants ()
  (let* ((sections (with-temp-buffer
                     (insert "CONSTANTS\n  Max = 3\n  Procs = {p1}\nSPECIFICATION Spec\n")
                     (tlaplus-cfg--prepare-buffer)
                     (tlaplus-cfg-sections)))
         (text (tlaplus-cfg-render
                (tlaplus-ob--apply-vars sections '((:var . (Max . 10))
                                                   (:var . (Procs . "{p1, p2}")))))))
    (should-not (string-match-p "Max = 3" text))
    (should (string-match-p "^SPECIFICATION Spec$" text))
    (should (string-match-p "Max = 10" text))
    (should (string-match-p "Procs = {p1, p2}" text))
    ;; Without :var the model is unchanged.
    (should (eq (tlaplus-ob--apply-vars sections nil) sections))))

(ert-deftest ob-tlaplus-test-latex-style-inlining ()
  (tlaplus-test-with-temp-dir dir
    (let ((tlaplus-tex-style-file (expand-file-name "tlatex.sty" dir)))
      (write-region "\\newcommand{\\defeq}{=}\n" nil tlaplus-tex-style-file)
      (let ((doc "\\documentclass{article}\n\\begin{document}\n\\begin{tlatex}\n\\end{tlatex}\n"))
        (should (string-search "\\newcommand{\\defeq}"
                               (tlaplus-ob-latex-inline-style doc 'latex nil)))
        ;; Not when the document loads the package, nor for other back-ends.
        (let ((pkg (replace-regexp-in-string "\\\\begin{document}"
                                             "\\\\usepackage{tlatex}\n\\\\begin{document}" doc)))
          (should (equal (tlaplus-ob-latex-inline-style pkg 'latex nil) pkg)))
        (should (equal (tlaplus-ob-latex-inline-style doc 'html nil) doc))))))

(ert-deftest ob-tlaplus-test-cfg-without-spec ()
  (ob-tlaplus-test-with-org ""
    (should-not (ob-tlaplus-test--execute "#+name: model"))))

;;;; With the TLA+ tools

(ert-deftest ob-tlaplus-test-check ()
  (skip-unless (tlaplus-test-tools-available-p))
  (ob-tlaplus-test-with-org
      "\n#+begin_src tlaplus :cfg model :invariant TypeOK :noweb yes :report table
<<counter>>
#+end_src

#+begin_src tlaplus-cfg :spec counter
CONSTANT Max = 1
SPECIFICATION Spec
INVARIANT Small
CHECK_DEADLOCK FALSE
#+end_src

#+begin_src tlaplus :cfg model :report trace :noweb yes
<<counter>>
#+end_src
"
    (should (equal (ob-tlaplus-test--execute "#+name: counter")
                   "FAIL Counter: Invariant Small is violated."))
    (should (equal (ob-tlaplus-test--execute ":invariant TypeOK")
                   '(("Model" "Status" "Distinct states" "Message") hline
                     ("Counter#TypeOK" "pass" 4 ""))))
    (should (equal (ob-tlaplus-test--execute ":spec counter")
                   "PASS Counter: 2 distinct states"))
    (should (string-match-p "\\`State 1: <Initial predicate>\nx = 0"
                            (ob-tlaplus-test--execute ":report trace")))))

(ert-deftest ob-tlaplus-test-var-knob ()
  (skip-unless (tlaplus-test-tools-available-p))
  (ob-tlaplus-test-with-org
      "\n#+begin_src tlaplus :cfg model :invariant TypeOK :var Max=6 :noweb yes
<<counter>>
#+end_src
"
    (should (equal (ob-tlaplus-test--execute ":var Max=6")
                   "PASS Counter#TypeOK: 7 distinct states"))))

(ert-deftest ob-tlaplus-test-cache ()
  (skip-unless (tlaplus-test-tools-available-p))
  (ob-tlaplus-test-with-org
      "\n#+begin_src tlaplus :cfg model :invariant TypeOK :cache yes :noweb yes
<<counter>>
#+end_src
"
    (let ((runs 0))
      (cl-letf* ((orig (symbol-function 'tlaplus-tlc-run-sync))
                 ((symbol-function 'tlaplus-tlc-run-sync)
                  (lambda (&rest args) (cl-incf runs) (apply orig args))))
        (should (equal (ob-tlaplus-test--execute ":cache yes")
                       "PASS Counter#TypeOK: 4 distinct states"))
        (should (equal (ob-tlaplus-test--execute ":cache yes")
                       "PASS Counter#TypeOK: 4 distinct states"))
        ;; The second evaluation is answered from the cached result.
        (should (= runs 1))
        (goto-char (point-min))
        (should (re-search-forward "^#\\+RESULTS\\[[0-9a-f]+\\]:" nil t))))))

(ert-deftest ob-tlaplus-test-parse-and-translate ()
  (skip-unless (tlaplus-test-tools-available-p))
  (ob-tlaplus-test-with-org
      "\n#+begin_src tlaplus :action parse :module Frag :extends Naturals
Foo == y + 1
#+end_src

#+begin_src tlaplus :action parse :noweb yes
<<counter>>
#+end_src

#+begin_src tlaplus :action translate
---- MODULE Loop ----
EXTENDS Naturals
(* --algorithm Loop
variables x = 0;
begin
  L: while x < 2 do x := x + 1; end while;
end algorithm; *)
\\* BEGIN TRANSLATION
\\* END TRANSLATION
====
#+end_src
"
    ;; Positions are the block's own, not the wrapping module's.
    (should (equal (ob-tlaplus-test--execute ":module Frag")
                   "Frag:1:8: error: Unknown operator: `y'."))
    (should (equal (ob-tlaplus-test--execute ":action parse :noweb")
                   "Counter parses without errors."))
    (let ((translated (ob-tlaplus-test--execute ":action translate")))
      (should (string-match-p "^Next == " translated))
      (should (string-match-p "^VARIABLES? .*pc" translated)))))

;;;; With TLATeX

(ert-deftest ob-tlaplus-test-typeset-and-export ()
  (skip-unless (tlaplus-test-tex-available-p t))
  (tlaplus-test-with-tex-cache
    (ob-tlaplus-test-with-org
        "\n#+begin_src tlaplus :action typeset :results latex :exports results
Next == x' = x + 1
#+end_src

#+begin_src tlaplus :action typeset :results file :file next.svg :exports results
Next == x' = x + 1
#+end_src
"
      (should (string-prefix-p "\\begin{tlatex}"
                               (ob-tlaplus-test--execute ":results latex")))
      (ob-tlaplus-test--execute ":file next.svg")
      (should (file-exists-p (expand-file-name "next.svg")))
      (goto-char (point-min))
      (should (search-forward "[[file:next.svg]]" nil t))
      (let ((org-export-use-babel nil))
        (let ((latex (org-export-as 'latex)))
          (should (string-search "inlined by ob-tlaplus" latex))
          (should (string-search "\\begin{tlatex}" latex)))
        (should (string-match-p "<img src=\"next.svg\"" (org-export-as 'html)))))))

(provide 'ob-tlaplus-test)
;;; ob-tlaplus-test.el ends here
