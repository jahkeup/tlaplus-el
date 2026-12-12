;;; tlaplus-mode-test.el --- Tests for tlaplus-mode  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-mode)

;;;; Helpers

(defun tlaplus-mode-test--face-at (text)
  "Return the face at the first occurrence of TEXT in the buffer."
  (save-excursion
    (goto-char (point-min))
    (search-forward text)
    (get-text-property (match-beginning 0) 'face)))

(defun tlaplus-mode-test--in-comment-p (text)
  "Return non-nil if the first occurrence of TEXT is inside a comment."
  (save-excursion
    (goto-char (point-min))
    (search-forward text)
    (nth 4 (syntax-ppss (match-beginning 0)))))

(defun tlaplus-mode-test--reindent (expected)
  "Strip indentation from EXPECTED, re-indent it and return the result."
  (with-temp-buffer
    (insert (replace-regexp-in-string "^[ \t]+" "" expected))
    (tlaplus-mode)
    (let ((tlaplus-indent-offset 4)
          (indent-tabs-mode nil))
      (indent-region (point-min) (point-max)))
    (buffer-string)))

(defmacro tlaplus-mode-test-indent (name text)
  "Define an indentation test NAME checking that TEXT is a fixed point."
  (declare (indent 1))
  `(ert-deftest ,(intern (format "tlaplus-mode-test-indent-%s" name)) ()
     (should (equal (tlaplus-mode-test--reindent ,text) ,text))))

;;;; Mode setup

(ert-deftest tlaplus-mode-test-auto-mode ()
  (should (eq (assoc-default "/x/Spec.tla" auto-mode-alist #'string-match)
              'tlaplus-mode)))

(ert-deftest tlaplus-mode-test-module-name ()
  (tlaplus-test-with-buffer #'tlaplus-mode "---- MODULE Foo_Bar ----\n====\n"
    (should (equal (tlaplus-module-name) "Foo_Bar"))))

;;;; Syntax

(ert-deftest tlaplus-mode-test-comments ()
  (tlaplus-test-with-buffer #'tlaplus-mode
      "A == 1 \\* line comment\n(* block (* nested *) still *)\nB == x \\/ y\n"
    (should (tlaplus-mode-test--in-comment-p "line comment"))
    (should (tlaplus-mode-test--in-comment-p "still"))
    (should-not (tlaplus-mode-test--in-comment-p "B =="))
    ;; \/ is an operator, not a comment.
    (should-not (tlaplus-mode-test--in-comment-p "y\n"))))

(ert-deftest tlaplus-mode-test-line-comment-in-string ()
  (tlaplus-test-with-buffer #'tlaplus-mode "S == \"a \\* b\"\nT == 1\n"
    (should-not (tlaplus-mode-test--in-comment-p "T =="))))

(ert-deftest tlaplus-mode-test-text-after-module-is-comment ()
  (tlaplus-test-with-buffer #'tlaplus-mode
      "---- MODULE M ----\nA == 1\n====\nfree text\n"
    (should-not (tlaplus-mode-test--in-comment-p "A =="))
    (should (tlaplus-mode-test--in-comment-p "free text"))))

(ert-deftest tlaplus-mode-test-pluscal-is-code ()
  (with-temp-buffer
    (insert-file-contents (tlaplus-test-fixture "Euclid.tla"))
    (tlaplus-mode)
    (font-lock-ensure)
    (should (= (length (tlaplus-pluscal-blocks)) 1))
    (should-not (tlaplus-mode-test--in-comment-p "while"))
    (should (eq (tlaplus-mode-test--face-at "while") 'font-lock-keyword-face))
    (should (eq (tlaplus-mode-test--face-at "Loop:") 'font-lock-constant-face))
    (should (tlaplus-mode-test--in-comment-p "BEGIN TRANSLATION"))))

(ert-deftest tlaplus-mode-test-pluscal-c-syntax ()
  (tlaplus-test-with-buffer #'tlaplus-mode
      "(* --algorithm A {\n  variables x = 0;\n  { x := 1; }\n} *)\nB == 2\n"
    (should (= (length (tlaplus-pluscal-blocks)) 1))
    (should (cdar (tlaplus-pluscal-blocks)))
    (should-not (tlaplus-mode-test--in-comment-p "x := 1"))
    (should-not (tlaplus-mode-test--in-comment-p "B =="))))

(ert-deftest tlaplus-mode-test-pluscal-keywords-only-in-algorithm ()
  (tlaplus-test-with-buffer #'tlaplus-mode "while == 1\n"
    (should-not (eq (tlaplus-mode-test--face-at "while") 'font-lock-keyword-face))))

(defun tlaplus-mode-test--type (text)
  "Insert TEXT one character at a time, querying syntax as an editor would."
  (dolist (c (string-to-list text))
    (insert c)
    (syntax-ppss)))

(ert-deftest tlaplus-mode-test-pluscal-typed-incrementally ()
  ;; "(*" and "--algorithm" typed on separate lines.
  (with-temp-buffer
    (tlaplus-mode)
    (tlaplus-mode-test--type "A == 1\n(*\n--algorithm foo {\n  { x := 1; }\n} *)\nB == 2\n")
    (should-not (tlaplus-mode-test--in-comment-p "x := 1"))
    (should-not (tlaplus-mode-test--in-comment-p "B =="))))

(ert-deftest tlaplus-mode-test-pluscal-removed-incrementally ()
  ;; Deleting "--algorithm" turns the block back into a comment.
  (with-temp-buffer
    (tlaplus-mode)
    (insert "(*\n--algorithm foo {\n  { x := 1; }\n} *)\nB == 2\n")
    (should-not (tlaplus-mode-test--in-comment-p "x := 1"))
    (goto-char (point-min))
    (search-forward "--algorithm")
    (replace-match "notes")
    (should (tlaplus-mode-test--in-comment-p "x := 1"))
    (should-not (tlaplus-mode-test--in-comment-p "B =="))))

;;;; Font lock

(ert-deftest tlaplus-mode-test-font-lock ()
  (with-temp-buffer
    (insert-file-contents (tlaplus-test-fixture "Counter.tla"))
    (tlaplus-mode)
    (font-lock-ensure)
    (should (eq (tlaplus-mode-test--face-at "MODULE") 'font-lock-keyword-face))
    (should (eq (tlaplus-mode-test--face-at "Counter ") 'font-lock-type-face))
    (should (eq (tlaplus-mode-test--face-at "Naturals") 'font-lock-type-face))
    (should (eq (tlaplus-mode-test--face-at "Next ==") 'font-lock-function-name-face))
    (should (eq (tlaplus-mode-test--face-at "Max\n") 'font-lock-variable-name-face))
    (should (eq (tlaplus-mode-test--face-at "\\in") 'font-lock-builtin-face))
    (should (eq (tlaplus-mode-test--face-at "x'") 'font-lock-variable-use-face))
    (should (eq (tlaplus-mode-test--face-at "/\\") 'font-lock-operator-face))))

(ert-deftest tlaplus-mode-test-font-lock-multiline-declaration ()
  (tlaplus-test-with-buffer #'tlaplus-mode "VARIABLES a,\n    b\nInit == a\n"
    (should (eq (tlaplus-mode-test--face-at "b\n") 'font-lock-variable-name-face))
    (should-not (eq (tlaplus-mode-test--face-at "a\n")
                    'font-lock-variable-name-face))))

(ert-deftest tlaplus-mode-test-proof-step ()
  (tlaplus-test-with-buffer #'tlaplus-mode "THEOREM T == TRUE\n<1>1. QED OBVIOUS\n"
    (should (eq (tlaplus-mode-test--face-at "<1>1.") 'font-lock-constant-face))
    (should (eq (tlaplus-mode-test--face-at "QED") 'font-lock-keyword-face))))

(ert-deftest tlaplus-mode-test-type-annotations ()
  (tlaplus-test-with-buffer #'tlaplus-mode
      "CONSTANT\n  \\* @type: Int;\n  Max\n(* @type: (Int) => Int; *)\nInc(n) == n + 1\nX == In|c(Max)\nY == 1 \\* @type is not an annotation here: no colon\n"
    (should (equal (tlaplus-mode-test--face-at "@type:")
                   '(font-lock-keyword-face font-lock-comment-face)))
    (should (equal (tlaplus-mode-test--face-at "Int;")
                   '(font-lock-type-face font-lock-comment-face)))
    (should (equal (tlaplus-type-annotation (nth 1 (assoc "Max" (tlaplus-definitions))))
                   "Int"))
    (should (equal (tlaplus-type-annotation (nth 1 (assoc "Inc" (tlaplus-definitions))))
                   "(Int) => Int"))
    (should-not (tlaplus-type-annotation (nth 1 (assoc "Y" (tlaplus-definitions)))))
    (let (doc)
      (tlaplus-eldoc-function (lambda (s &rest _) (setq doc s)))
      (should (equal doc "Inc(n) == n + 1    : (Int) => Int")))))

;;;; Indentation

(tlaplus-mode-test-indent conjunction-list
  "Next == /\\ x < Max
        /\\ x' = x + 1
")

(tlaplus-mode-test-indent nested-junctions
  "Next == /\\ a
        /\\ \\/ b
           \\/ c
        /\\ d
")

(tlaplus-mode-test-indent body-on-next-line
  "Init ==
    /\\ x = 0
    /\\ y = 0
")

(tlaplus-mode-test-indent if-then-else
  "Foo == IF x > 0
       THEN 1
       ELSE 2
")

(tlaplus-mode-test-indent let-in
  "Foo == LET a == 1
           b == 2
       IN  a + b
")

(tlaplus-mode-test-indent case-arms
  "Foo == CASE x = 1 -> 2
         [] OTHER -> 3
")

(tlaplus-mode-test-indent brackets
  "Rec == [a |-> 1,
        b |-> 2]
")

(tlaplus-mode-test-indent continuation-after-bullet
  "Next == /\\ x' =
               x + 1
        /\\ UNCHANGED y
")

(tlaplus-mode-test-indent toplevel
  "---- MODULE M ----
EXTENDS Naturals
VARIABLE x
Foo == 1
Bar == 2
====
")

(tlaplus-mode-test-indent pluscal
  "(* --algorithm A
variables x = 0;
begin
    Lbl:
        while x < 3 do
            if x = 1 then
                skip;
            else
                x := x + 1;
            end if;
        end while;
        either x := 1;
        or x := 2;
        end either;
end algorithm; *)
")

(tlaplus-mode-test-indent pluscal-process
  "(* --algorithm A
variables x = 0;
process P \\in 1..2
variables y = 0;
begin
    L: y := 1;
end process;
end algorithm; *)
")

(ert-deftest tlaplus-mode-test-indent-keeps-point-offset ()
  (tlaplus-test-with-buffer #'tlaplus-mode "Next == /\\ a\n/\\ |b\n"
    (tlaplus-indent-line)
    (should (looking-at-p "b"))
    (should (= (current-indentation) 8))))

;; Real specs must survive a full re-indent unchanged.
(ert-deftest tlaplus-mode-test-indent-fixtures-are-fixed-points ()
  (dolist (f '("Counter.tla" "Euclid.tla"))
    (let ((text (with-temp-buffer
                  (insert-file-contents (tlaplus-test-fixture f))
                  (buffer-string))))
      (should (equal (tlaplus-mode-test--reindent text) text)))))

;;;; Definitions, imenu, completion, eldoc, xref

(ert-deftest tlaplus-mode-test-definitions ()
  (with-temp-buffer
    (insert-file-contents (tlaplus-test-fixture "Counter.tla"))
    (tlaplus-mode)
    (let ((defs (tlaplus-definitions)))
      (should (equal (mapcar #'car defs)
                     '("Max" "x" "TypeOK" "Init" "Next" "Spec" "Bounded")))
      (should (eq (nth 2 (assoc "Max" defs)) 'constant))
      (should (eq (nth 2 (assoc "x" defs)) 'variable)))
    (let ((index (tlaplus-imenu-create-index)))
      (should (equal (mapcar #'car index) '("Definitions" "Constants" "Variables")))
      (should (assoc "Next" (cdr (assoc "Definitions" index)))))))

(ert-deftest tlaplus-mode-test-definitions-skip-comments-and-params ()
  (tlaplus-test-with-buffer #'tlaplus-mode
      "CONSTANTS N, Op(_, _)\n(*\nHidden == 1\n*)\nF(a, b) == a\nf[i \\in 1..3] == i\n"
    (should (equal (mapcar #'car (tlaplus-definitions)) '("N" "Op" "F" "f")))))

(ert-deftest tlaplus-mode-test-completion ()
  (tlaplus-test-with-buffer #'tlaplus-mode "Invariant == 1\nX == Inv|\n"
    (pcase-let ((`(,beg ,end ,table . ,_) (tlaplus-completion-at-point)))
      (should (equal (buffer-substring beg end) "Inv"))
      (should (member "Invariant" (all-completions "Inv" table)))))
  (tlaplus-test-with-buffer #'tlaplus-mode "X == a \\sub|\n"
    (pcase-let ((`(,beg ,end ,table . ,_) (tlaplus-completion-at-point)))
      (should (equal (buffer-substring beg end) "\\sub"))
      (should (member "\\subseteq" (all-completions "\\sub" table))))))

(ert-deftest tlaplus-mode-test-eldoc ()
  (tlaplus-test-with-buffer #'tlaplus-mode "Inc(n) ==   n + 1\nX == In|c(2)\n"
    (let (doc)
      (tlaplus-eldoc-function (lambda (s &rest _) (setq doc s)))
      (should (equal doc "Inc(n) == n + 1")))))

(ert-deftest tlaplus-mode-test-xref-across-modules ()
  (let ((buf (find-file-noselect (tlaplus-test-fixture "Small.tla"))))
    (unwind-protect
        (with-current-buffer buf
          (let ((xrefs (xref-backend-definitions 'tlaplus "Bounded")))
            (should (= (length xrefs) 1))
            (should (string-suffix-p
                     "Counter.tla"
                     (xref-location-group (xref-item-location (car xrefs))))))
          (should (member "Small" (xref-backend-identifier-completion-table
                                   'tlaplus))))
      (kill-buffer buf))))

(ert-deftest tlaplus-mode-test-other-file ()
  (with-temp-buffer
    (tlaplus-mode)
    (should (equal (assoc-default "x.tla" ff-other-file-alist #'string-match)
                   '((".cfg"))))))

(ert-deftest tlaplus-mode-test-prettify ()
  ;; Emacs 31 drops symbols the frame cannot display, which depends on the
  ;; terminal's coding system in batch runs (e.g. Linux CI without a
  ;; locale); assume a frame that displays them.
  (cl-letf (((symbol-function 'char-displayable-on-frame-p) (lambda (&rest _) t)))
    (tlaplus-test-with-buffer #'tlaplus-mode "A == x <=> y \\* x <= y\n"
      (prettify-symbols-mode 1)
      (font-lock-ensure)
      (goto-char (point-min))
      (search-forward "<=>")
      (should (get-text-property (match-beginning 0) 'composition))
      (search-forward "<=")
      (should-not (get-text-property (match-beginning 0) 'composition)))))

(ert-deftest tlaplus-mode-test-prettify-predicate ()
  ;; Which symbols compose, independent of fonts and frames.
  (tlaplus-test-with-buffer #'tlaplus-mode "A == x <=> y /\\ z \\* x <= y\n"
    (cl-flet ((composes (text)
                (goto-char (point-min))
                (search-forward text)
                (tlaplus--prettify-compose-p (match-beginning 0) (match-end 0) text)))
      (should (composes "<=>"))
      (should (composes "/\\"))
      ;; Not a "<=" inside "<=>", and nothing in comments.
      (goto-char (point-min))
      (search-forward "<=>")
      (should-not (tlaplus--prettify-compose-p (match-beginning 0) (+ 2 (match-beginning 0))
                                               "<="))
      (should-not (composes "<= y")))))

(provide 'tlaplus-mode-test)
;;; tlaplus-mode-test.el ends here
