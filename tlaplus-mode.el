;;; tlaplus-mode.el --- Major mode for TLA+ and PlusCal  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Jacob Vallejo

;; Author: Jacob Vallejo <jake@jahkeup.com>
;; Assisted-by: Claude Code:claude-opus-5-5
;; URL: https://github.com/jahkeup/tlaplus-el

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; `tlaplus-mode' edits TLA+ modules (.tla files).  It provides:
;;
;; - syntax for nested (* ... *) block comments and \* line comments,
;;   with PlusCal algorithms inside "(* --algorithm ... *)" treated as
;;   code rather than as a comment;
;; - font-lock for TLA+, TLAPS proofs and PlusCal;
;; - indentation aware of /\ and \/ junction lists, IF/THEN/ELSE,
;;   LET/IN, CASE arms, brackets and PlusCal blocks;
;; - imenu, xref, eldoc and completion-at-point over definitions;
;; - Unicode rendering via `prettify-symbols-mode';
;; - `ff-find-other-file' between a spec and its TLC model (.cfg).

;;; Code:

(require 'tlaplus-core)
(require 'rx)
(require 'subr-x)
(require 'xref)
(require 'find-file)

(declare-function tlaplus-flymake-setup "tlaplus-flymake")
(declare-function tlaplus-test-dwim "tlaplus-project")
(declare-function tlaplus-run-model "tlaplus-project")
(declare-function tlaplus-run-suite "tlaplus-project")
(declare-function tlaplus-check-assertion "tlaplus-project")
(declare-function tlaplus-rerun "tlaplus-project")
(declare-function tlaplus-sany-check "tlaplus-tlc")
(declare-function tlaplus-repl "tlaplus-tlc")
(declare-function tlaplus-pcal-translate "tlaplus-pcal")
(declare-function tlaplus-tex-buffer "tlaplus-tex")
(declare-function tlaplus-check-inductive "tlaplus-apalache")
(declare-function tlaplus-doctor "tlaplus-doctor")
(declare-function tlaplus-apalache-typecheck "tlaplus-apalache")

(defcustom tlaplus-indent-offset 4
  "Basic indentation step for TLA+ and PlusCal code."
  :group 'tlaplus
  :type 'integer
  :safe #'integerp)

(defcustom tlaplus-mode-hook nil
  "Hook run when entering `tlaplus-mode'."
  :group 'tlaplus
  :type 'hook
  :options '(prettify-symbols-mode flymake-mode tlaplus-flymake-setup))

;;;; Vocabulary

(defconst tlaplus-keywords
  '("ASSUME" "ASSUMPTION" "AXIOM" "CASE" "CHOOSE" "CONSTANT" "CONSTANTS"
    "DOMAIN" "ELSE" "ENABLED" "EXCEPT" "EXTENDS" "IF" "IN" "INSTANCE"
    "LAMBDA" "LET" "LOCAL" "MODULE" "OTHER" "RECURSIVE" "SUBSET" "THEN"
    "THEOREM" "UNCHANGED" "UNION" "VARIABLE" "VARIABLES" "WITH")
  "TLA+ reserved words.")

(defconst tlaplus-proof-keywords
  '("ACTION" "BY" "COROLLARY" "DEF" "DEFINE" "DEFS" "HAVE" "HIDE" "LEMMA"
    "NEW" "OBVIOUS" "OMITTED" "ONLY" "PICK" "PROOF" "PROPOSITION" "PROVE"
    "QED" "STATE" "SUFFICES" "TAKE" "TEMPORAL" "USE" "WITNESS")
  "TLAPS proof language keywords.")

(defconst tlaplus-constants '("TRUE" "FALSE" "BOOLEAN" "STRING")
  "TLA+ built-in constants.")

(defconst tlaplus-standard-modules
  '("Naturals" "Integers" "Reals" "Sequences" "FiniteSets" "Bags" "TLC"
    "TLCExt" "RealTime" "Json" "Randomization" "Toolbox")
  "Modules shipped with the TLA+ tools.")

(defconst tlaplus-standard-operators
  '("Nat" "Int" "Real" "Infinity" "Seq" "Len" "Head" "Tail" "Append"
    "SubSeq" "SelectSeq" "Cardinality" "IsFiniteSet" "EmptyBag" "IsABag"
    "BagIn" "BagToSet" "SetToBag" "BagUnion" "BagCardinality" "BagOfAll"
    "CopiesIn" "SubBag" "Print" "PrintT" "Assert" "AssertEq" "AssertError"
    "JavaTime" "TLCGet" "TLCSet" "TLCEval" "Permutations" "SortSeq"
    "RandomElement" "Any" "ToString" "TLCModelValue" "Trace" "ToTrace"
    "CounterExample" "PickSuccessor")
  "Operators defined by the standard modules.")

(defconst tlaplus-backslash-operators
  '("\\in" "\\notin" "\\cup" "\\cap" "\\union" "\\intersect" "\\subseteq"
    "\\subset" "\\supseteq" "\\supset" "\\sqsubseteq" "\\sqsupseteq"
    "\\sqcup" "\\sqcap" "\\A" "\\E" "\\AA" "\\EE" "\\X" "\\times" "\\div"
    "\\o" "\\circ" "\\bullet" "\\star" "\\cdot" "\\leq" "\\geq" "\\ll"
    "\\gg" "\\prec" "\\succ" "\\preceq" "\\succeq" "\\sim" "\\simeq"
    "\\approx" "\\asymp" "\\cong" "\\doteq" "\\propto" "\\equiv" "\\land"
    "\\lor" "\\lnot" "\\neg" "\\uplus" "\\wr" "\\oplus" "\\ominus"
    "\\otimes" "\\odot" "\\oslash" "\\bigcirc")
  "TLA+ operators written with a leading backslash.")

(defconst tlaplus-pluscal-keywords
  '("algorithm" "assert" "await" "begin" "call" "define" "do" "either"
    "else" "elsif" "end" "fair" "goto" "if" "macro" "or" "print"
    "procedure" "process" "return" "skip" "then" "variable" "variables"
    "when" "while" "with")
  "PlusCal (P- and C-syntax) keywords.")

;;;; Syntax

(defun tlaplus--ppss (pos)
  "Return `syntax-ppss' at POS, preserving point and the match data.
`syntax-ppss' may run `syntax-propertize', which searches the buffer."
  (save-match-data (save-excursion (syntax-ppss pos))))

(defvar tlaplus-mode-syntax-table
  (let ((st (make-syntax-table)))
    ;; Nested (* ... *) block comments.  \* line comments use style b
    ;; and are applied by `tlaplus-syntax-propertize'.
    (modify-syntax-entry ?\( "()1n" st)
    (modify-syntax-entry ?\) ")(4n" st)
    (modify-syntax-entry ?* ". 23n" st)
    (modify-syntax-entry ?\n "> b" st)
    (modify-syntax-entry ?\\ "\\" st)
    (modify-syntax-entry ?_ "_" st)
    (modify-syntax-entry ?\" "\"" st)
    (modify-syntax-entry ?' "." st)
    (modify-syntax-entry ?\[ "(]" st)
    (modify-syntax-entry ?\] ")[" st)
    (modify-syntax-entry ?{ "(}" st)
    (modify-syntax-entry ?} "){" st)
    (dolist (c '(?/ ?= ?< ?> ?~ ?# ?& ?| ?+ ?- ?. ?: ?@ ?! ?$ ?% ?^ ?, ?\;))
      (modify-syntax-entry c "." st))
    st)
  "Syntax table for `tlaplus-mode'.")

(defconst tlaplus--pluscal-open-re
  (rx "(*" (* (in " \t\n*")) "--" (? "fair" (+ (in " \t\n"))) "algorithm"
      symbol-end)
  "Regexp matching the start of a PlusCal algorithm comment.")

(defvar-local tlaplus--pluscal-cache nil
  "Cons of (TICK . BLOCKS) caching `tlaplus-pluscal-blocks'.")

(defun tlaplus--line-comment-before-p (pos)
  "Return non-nil if POS is preceded by a \\* line comment on its line."
  (save-excursion
    (goto-char pos)
    (let ((bol (line-beginning-position)))
      (search-backward "\\*" bol t))))

(defun tlaplus--pluscal-block-end (start)
  "Return the position of the closing \"*)\" of the algorithm at START.
START is the position of the opening \"(*\".  Return nil if the
algorithm is not (yet) terminated."
  (save-excursion
    (goto-char start)
    (when (re-search-forward tlaplus--pluscal-open-re nil t)
      (skip-chars-forward " \t\n")
      (skip-syntax-forward "w_")
      (skip-chars-forward " \t\n")
      (let ((after
             (if (eq (char-after) ?{)
                 ;; C-syntax: the comment closes after the matching brace.
                 (with-syntax-table tlaplus-mode-syntax-table
                   (let ((parse-sexp-ignore-comments nil)
                         (parse-sexp-lookup-properties nil))
                     (ignore-errors (scan-lists (point) 1 0))))
               ;; P-syntax: "end algorithm".
               (re-search-forward (rx symbol-start "end" (+ (in " \t\n"))
                                      "algorithm" symbol-end)
                                  nil t))))
        (when (and after (goto-char after) (search-forward "*)" nil t))
          (- (point) 2))))))

(defun tlaplus-pluscal-blocks ()
  "Return a list of (START . END) for each PlusCal algorithm in the buffer.
START is the position of the opening \"(*\" and END that of the
closing \"*)\", or nil when the algorithm is unterminated."
  (let ((tick (buffer-chars-modified-tick)))
    (if (eql (car tlaplus--pluscal-cache) tick)
        (cdr tlaplus--pluscal-cache)
      (let ((blocks nil) (case-fold-search nil))
        (save-excursion
          (save-match-data
            (goto-char (point-min))
            (while (re-search-forward tlaplus--pluscal-open-re nil t)
              (let ((start (match-beginning 0)))
                (unless (tlaplus--line-comment-before-p start)
                  (let ((end (tlaplus--pluscal-block-end start)))
                    (push (cons start end) blocks)
                    (goto-char (if end (+ end 2) (point-max)))))))))
        (setq blocks (nreverse blocks))
        (setq tlaplus--pluscal-cache (cons tick blocks))
        blocks))))

(defun tlaplus-pluscal-block-at (&optional pos)
  "Return the (START . END) PlusCal block containing POS, or nil."
  (let ((pos (or pos (point))))
    (seq-find (lambda (b)
                (and (> pos (car b))
                     (or (null (cdr b)) (< pos (+ (cdr b) 2)))))
              (tlaplus-pluscal-blocks))))

(defun tlaplus--put-syntax (beg end syntax start stop)
  "Give the chars in BEG..END SYNTAX when they are within START..STOP."
  (when (and (< beg stop) (> end start))
    (put-text-property (max beg start) (min end stop)
                       'syntax-table (string-to-syntax syntax))))

(defun tlaplus--last-module-end ()
  "Return the end of the line holding the buffer's last \"====\", or nil."
  (save-excursion
    (goto-char (point-max))
    (when (re-search-backward "^====+[ \t]*$" nil t)
      (line-end-position))))

(defun tlaplus--syntax-propertize-extend-region (start end)
  "Extend the START..END region to cover PlusCal delimiters that may change.
The \"(*\" opening an algorithm can lie well before an edit that makes
or unmakes the algorithm, e.g. typing \"--algorithm\" on the next line.
Re-propertize from the opener of any block containing START, and from
a previously neutralised opener that no longer starts a block."
  (let ((new start)
        (case-fold-search nil))
    (when-let* ((block (tlaplus-pluscal-block-at start)))
      (setq new (min new (car block))))
    (save-excursion
      (goto-char start)
      (let ((dot (string-to-syntax ".")) found)
        (while (and (not found) (search-backward "(*" nil t))
          (when (equal (get-text-property (point) 'syntax-table) dot)
            (setq found t)
            (unless (assq (point) (tlaplus-pluscal-blocks))
              (setq new (min new (point))))))))
    (when (< new start)
      (syntax-ppss-flush-cache new)
      (cons new end))))

(defun tlaplus-syntax-propertize (start end)
  "Apply syntax properties between START and END.
Marks \\* line comments, makes PlusCal algorithm delimiters plain
punctuation so the algorithm is treated as code, and turns any text
after the module's final \"====\" into a comment."
  (let ((case-fold-search nil))
    (tlaplus--syntax-propertize start end)))

(defun tlaplus--syntax-propertize (start end)
  "Implementation of `tlaplus-syntax-propertize' for START to END."
  (save-excursion
    ;; PlusCal algorithm delimiters.
    (dolist (block (tlaplus-pluscal-blocks))
      (tlaplus--put-syntax (car block) (+ (car block) 2) "." start end)
      (when (cdr block)
        (tlaplus--put-syntax (cdr block) (+ (cdr block) 2) "." start end)))
    ;; \* line comments outside strings and comments.
    (goto-char start)
    (while (search-forward "\\*" end t)
      (let ((bs (- (point) 2)))
        (unless (nth 8 (tlaplus--ppss bs))
          (put-text-property bs (1+ bs) 'syntax-table (string-to-syntax "< b"))
          (forward-line 0)
          (goto-char (min end (line-end-position))))))
    ;; Trailing text after the final module terminator.
    (when-let* ((eom (tlaplus--last-module-end))
                ((< eom (point-max)))
                ((and (>= eom start) (< eom end))))
      (put-text-property eom (1+ eom) 'syntax-table (string-to-syntax "!")))))

;;;; Font lock

(defun tlaplus--in-pluscal-matcher (regexp)
  "Return a font-lock matcher for REGEXP limited to PlusCal blocks."
  (lambda (limit)
    (let (found)
      (while (and (not found) (re-search-forward regexp limit t))
        (when (and (tlaplus-pluscal-block-at (match-beginning 0))
                   (not (nth 8 (tlaplus--ppss (match-beginning 0)))))
          (setq found t)))
      found)))

(defconst tlaplus--identifier-re "[A-Za-z0-9_]*[A-Za-z][A-Za-z0-9_]*"
  "Regexp matching a TLA+ identifier.")

(defconst tlaplus--definition-re
  (concat "^\\(?:LOCAL[ \t]+\\)?\\(" tlaplus--identifier-re "\\)"
          "[ \t]*\\(?:([^)\n]*)\\|\\[[^]\n]*\\]\\)?[ \t]*==")
  "Regexp matching a top-level operator or function definition.
Group 1 is the defined name.")

(defconst tlaplus--declaration-re
  (rx line-start (? "LOCAL" (+ blank))
      (group (or "CONSTANTS" "CONSTANT" "VARIABLES" "VARIABLE"))
      symbol-end)
  "Regexp matching a CONSTANT(S) or VARIABLE(S) declaration.")

(defun tlaplus--declaration-end ()
  "Return the end of the declaration starting at point."
  (save-excursion
    (forward-line 1)
    (while (and (not (eobp))
                (looking-at-p "[ \t]+\\S-\\|[ \t]*$")
                (not (looking-at-p "[ \t]*$")))
      (forward-line 1))
    (point)))

(defconst tlaplus--type-annotation-re
  "\\(@type\\(?:Alias\\)?:\\)[ \t]*\\([^;]*\\);?"
  "Regexp matching an Apalache type annotation; group 2 is the type.")

(defun tlaplus--annotation-matcher (limit)
  "Font-lock matcher for type annotations inside comments before LIMIT."
  (let (found)
    (while (and (not found) (re-search-forward tlaplus--type-annotation-re limit t))
      (when (nth 4 (tlaplus--ppss (match-beginning 0)))
        (setq found t)))
    found))

(defvar tlaplus-font-lock-keywords
  `(;; Module header and footer.
    ("^\\(-\\{4,\\}\\)[ \t]*\\(MODULE\\)[ \t]+\\([A-Za-z0-9_]+\\)[ \t]*\\(-\\{4,\\}\\)"
     (1 font-lock-comment-delimiter-face)
     (2 font-lock-keyword-face)
     (3 font-lock-type-face)
     (4 font-lock-comment-delimiter-face))
    ("^\\(?:-\\{4,\\}\\|=\\{4,\\}\\)[ \t]*$" . font-lock-comment-delimiter-face)
    ;; EXTENDS / INSTANCE module names.
    (,(rx symbol-start (or "EXTENDS" "INSTANCE") symbol-end)
     (,(rx symbol-start (+ (in "A-Za-z0-9_")) symbol-end)
      (save-excursion (skip-chars-forward "^\n") (point))
      nil
      (0 (unless (member (match-string 0) '("WITH" "LOCAL"))
           font-lock-type-face))))
    ;; Definitions.
    (,tlaplus--definition-re 1 font-lock-function-name-face)
    (,(concat "^[ \t]+\\(" tlaplus--identifier-re
              "\\)[ \t]*\\(?:([^)\n]*)\\|\\[[^]\n]*\\]\\)?[ \t]*==")
     1 font-lock-function-name-face)
    (,(rx line-start (* blank)
          (or "THEOREM" "LEMMA" "PROPOSITION" "COROLLARY" "AXIOM" "ASSUME")
          (+ blank) (group (+ (in "A-Za-z0-9_"))) (* blank) "==")
     1 font-lock-function-name-face)
    ;; Declared constants and variables (possibly spanning lines).
    (,tlaplus--declaration-re
     (,(rx symbol-start (+ (in "A-Za-z0-9_")) symbol-end)
      (tlaplus--declaration-end)
      nil
      (0 font-lock-variable-name-face)))
    ;; Reserved words.
    (,(regexp-opt (append tlaplus-keywords tlaplus-proof-keywords) 'symbols)
     . font-lock-keyword-face)
    (,(regexp-opt tlaplus-constants 'symbols) . font-lock-constant-face)
    (,(regexp-opt tlaplus-standard-operators 'symbols) . font-lock-builtin-face)
    (,(rx symbol-start (or "WF_" "SF_")) . font-lock-builtin-face)
    ;; Proof step labels such as <1>2. and <2>a.
    (,(rx "<" (+ digit) ">" (* (in "A-Za-z0-9")) (? ".")) . font-lock-constant-face)
    ;; Backslash and temporal operators.
    (,(rx "\\" (+ (in "A-Za-z"))) . font-lock-builtin-face)
    (,(rx (or "[]" "<>" "~>" "-+->")) . font-lock-builtin-face)
    ("/\\\\\\|\\\\/" . 'font-lock-operator-face)
    ;; Primed variables.
    (,(rx symbol-start (group (+ (in "A-Za-z0-9_"))) "'")
     1 'font-lock-variable-use-face)
    ;; Numbers.
    (,(rx symbol-start (or (+ digit) (seq "\\" (in "bBoOhH") (+ alnum)))
          symbol-end)
     . 'font-lock-number-face)
    ;; Apalache type annotations in comments: \* @type: Int -> Bool;
    (tlaplus--annotation-matcher
     (1 'font-lock-keyword-face prepend)
     (2 'font-lock-type-face prepend))
    ;; PlusCal.
    (,(tlaplus--in-pluscal-matcher
       (regexp-opt tlaplus-pluscal-keywords 'symbols))
     0 font-lock-keyword-face t)
    (,(tlaplus--in-pluscal-matcher
       (rx line-start (* blank) (group (+ (in "A-Za-z0-9_"))) ":" (not (in "="))))
     1 font-lock-constant-face t)
    (,(tlaplus--in-pluscal-matcher
       (rx "--" (? "fair" (+ blank)) "algorithm" (+ (in " \t\n"))
           (group (+ (in "A-Za-z0-9_")))))
     1 font-lock-type-face t))
  "Font-lock keywords for `tlaplus-mode'.")

;;;; Prettify symbols

(defcustom tlaplus-prettify-symbols-alist
  '(("/\\" . ?∧) ("\\/" . ?∨) ("\\land" . ?∧) ("\\lor" . ?∨)
    ("~" . ?¬) ("\\lnot" . ?¬) ("\\neg" . ?¬)
    ("=>" . ?⇒) ("<=>" . ?⇔) ("\\equiv" . ?≡) ("==" . ?≜)
    ("\\A" . ?∀) ("\\E" . ?∃) ("\\AA" . ?∀) ("\\EE" . ?∃)
    ("\\in" . ?∈) ("\\notin" . ?∉) ("#" . ?≠) ("/=" . ?≠)
    ("\\cup" . ?∪) ("\\union" . ?∪) ("\\cap" . ?∩) ("\\intersect" . ?∩)
    ("\\subseteq" . ?⊆) ("\\subset" . ?⊂) ("\\supseteq" . ?⊇)
    ("\\supset" . ?⊃) ("\\X" . ?×) ("\\times" . ?×) ("\\div" . ?÷)
    ("\\o" . ?∘) ("\\circ" . ?∘) ("\\cdot" . ?⋅)
    ("<=" . ?≤) ("=<" . ?≤) ("\\leq" . ?≤) (">=" . ?≥) ("\\geq" . ?≥)
    ("[]" . ?□) ("<>" . ?◇) ("~>" . ?↝) ("-+->" . ?⇸)
    ("->" . ?→) ("|->" . ?↦) ("<<" . ?⟨) (">>" . ?⟩)
    ("|-" . ?⊢) ("\\prec" . ?≺) ("\\succ" . ?≻) ("\\sqsubseteq" . ?⊑)
    ("\\oplus" . ?⊕) ("\\otimes" . ?⊗) ("\\uplus" . ?⊎))
  "Symbols displayed by `prettify-symbols-mode' in TLA+ buffers.
These mirror the Unicode forms accepted by the TLA+ 1.8 tools."
  :group 'tlaplus
  :type '(alist :key-type string :value-type character))

(defun tlaplus--prettify-compose-p (start end match)
  "Return non-nil if MATCH between START and END should be prettified."
  (and (not (nth 8 (tlaplus--ppss start)))
       ;; Do not split longer operators: [] inside [][Next]_v is fine,
       ;; but "<=" must not compose inside "<=>".
       (not (and (member match '("<=" "=>" "->" "<<" ">>" "~" "|-" "<>" "#"))
                 (or (memq (char-after end) '(?> ?= ?- ?+ ?<))
                     (memq (char-before start) '(?< ?= ?- ?| ?#)))))
       (prettify-symbols-default-compose-p start end match)))

;;;; Indentation

(defconst tlaplus--toplevel-re
  (rx line-start (* blank)
      (or (seq (>= 4 "-") (* blank) "MODULE")
          (seq (>= 4 (in "=-")) (* blank) line-end)
          (seq (or "EXTENDS" "CONSTANT" "CONSTANTS" "VARIABLE" "VARIABLES"
                   "ASSUME" "ASSUMPTION" "AXIOM" "THEOREM" "LEMMA"
                   "PROPOSITION" "COROLLARY" "INSTANCE" "LOCAL" "RECURSIVE")
               symbol-end)))
  "Lines that always start in column zero.")

(defconst tlaplus--bullet-re "\\(?:/\\\\\\|\\\\/\\)"
  "Regexp matching a conjunction or disjunction bullet.")

(defconst tlaplus--continuation-end-re
  (rx (or "==" "/\\" "\\/" "=>" "<=>" "=" "#" "+" "-" "*" "\\in" "\\notin"
          "\\cup" "\\cap" "\\subseteq" "->" "|->" "," ":" "@@" ":>" "\\o"
          (seq symbol-start (or "THEN" "ELSE" "IN" "LET" "CHOOSE" "EXCEPT"
                                "CASE")
               symbol-end))
      (* blank) line-end)
  "Regexp matching the end of a line that continues on the next.")

(defun tlaplus--code-line-p ()
  "Return non-nil if the current line has code outside a comment."
  (save-excursion
    (back-to-indentation)
    (and (not (eolp))
         (not (nth 8 (tlaplus--ppss (point))))
         (not (looking-at-p "\\\\\\*\\|(\\*")))))

(defun tlaplus--previous-code-line ()
  "Move to the previous line holding code.  Return nil at the beginning."
  (let (found)
    (while (and (not found) (zerop (forward-line -1)))
      (when (tlaplus--code-line-p) (setq found t)))
    found))

(defun tlaplus--line-code-end ()
  "Return the end of the current line's code, before any trailing comment."
  (save-excursion
    (end-of-line)
    (let ((ppss (tlaplus--ppss (point))))
      (when (nth 4 ppss) (goto-char (nth 8 ppss))))
    (skip-chars-backward " \t")
    (point)))

(defun tlaplus--line-continues-p ()
  "Return non-nil if the current line ends with a continuing operator."
  (let ((end (tlaplus--line-code-end)))
    (save-excursion
      (and (not (save-excursion
                  (back-to-indentation)
                  (looking-at-p "-\\{4,\\}\\|=\\{4,\\}")))
           (progn (goto-char end)
                  (looking-back tlaplus--continuation-end-re
                                (line-beginning-position)))))))

(defun tlaplus--bullets-on-line ()
  "Return the list of (COLUMN . BULLET) starting junction items on this line.
A bullet starts an item when it is the first token on the line, or
follows \"==\", an opening bracket, another bullet, THEN, ELSE, IN,
\"->\" or \":\"."
  (save-excursion
    (let ((end (tlaplus--line-code-end)) items)
      (back-to-indentation)
      (while (re-search-forward tlaplus--bullet-re end t)
        (let ((beg (match-beginning 0))
              (bullet (match-string-no-properties 0)))
          (when (and (not (nth 8 (tlaplus--ppss beg)))
                     (save-excursion
                       (goto-char beg)
                       (skip-chars-backward " \t")
                       (or (bolp)
                           (looking-back
                            (rx (or "==" "(" "[" "{" "/\\" "\\/" "->" ":" ","
                                    (seq symbol-start
                                         (or "THEN" "ELSE" "IN" "LET")
                                         symbol-end)))
                            (line-beginning-position)))))
            (push (cons (save-excursion (goto-char beg) (current-column))
                        bullet)
                  items))))
      (nreverse items))))

(defun tlaplus--toplevel-line-p ()
  "Return non-nil if the current line begins a top-level unit."
  (save-excursion
    (back-to-indentation)
    (and (zerop (current-column))
         (not (eolp))
         (not (nth 8 (tlaplus--ppss (point)))))))

(defun tlaplus--junction-column (bullet)
  "Return the column for a line starting with BULLET, or nil.
Looks backwards for the nearest junction list with the same bullet,
otherwise the nearest list of any kind."
  (save-excursion
    (let ((limit-col most-positive-fixnum) same other done)
      (while (and (not done) (tlaplus--previous-code-line))
        (let ((indent (current-indentation)))
          (dolist (item (reverse (tlaplus--bullets-on-line)))
            (when (< (car item) limit-col)
              (cond ((and (not same) (equal (cdr item) bullet))
                     (setq same (car item)))
                    ((not other) (setq other (car item))))))
          (setq limit-col (min limit-col (1+ indent)))
          (when (or same (tlaplus--toplevel-line-p)) (setq done t))))
      (or same other))))

(defun tlaplus--matching-keyword-column (openers closers)
  "Return the column of the nearest unmatched OPENERS keyword before point.
CLOSERS are keywords that close an intervening opener.  The search
stops at the start of the enclosing top-level definition."
  (save-excursion
    (let ((depth 0)
          (bound (save-excursion (forward-line -1) (tlaplus--unit-start)))
          (re (regexp-opt (append openers closers) 'symbols))
          col)
      (while (and (not col) (re-search-backward re bound t))
        (unless (nth 8 (tlaplus--ppss (point)))
          (cond ((member (match-string 0) closers) (cl-incf depth))
                ((zerop depth) (setq col (current-column)))
                (t (cl-decf depth)))))
      col)))

(defun tlaplus--item-text-column ()
  "Return the column of the text of the line's last junction item.
Without junction bullets, return the line's indentation."
  (save-excursion
    (if-let* ((last-item (car (last (tlaplus--bullets-on-line)))))
        (progn
          (move-to-column (car last-item))
          (forward-char 2)
          (skip-chars-forward " \t")
          (current-column))
      (current-indentation))))

(defconst tlaplus--pluscal-header-re
  (rx (or (seq line-start (* blank) (? "fair" (+ blank) (? "+") (* blank))
               (or "process" "procedure" "macro" "define") symbol-end)
          (seq "--" (? "fair" (+ blank)) "algorithm" symbol-end)))
  "Regexp matching the header of a PlusCal algorithm, process or procedure.")

(defun tlaplus--pluscal-header-indent (bound)
  "Return the indentation of the nearest PlusCal header after BOUND."
  (save-excursion
    (forward-line 0)
    (let (indent)
      (while (and (not indent)
                  (re-search-backward tlaplus--pluscal-header-re bound t))
        (unless (nth 4 (tlaplus--ppss (point)))
          (setq indent (current-indentation))))
      indent)))

(defun tlaplus--pluscal-opener-indent (opener bound)
  "Return the indentation of the line opening the unclosed OPENER block.
Blocks closed by \"end OPENER\" are skipped.  Search back to BOUND."
  (save-excursion
    (forward-line 0)
    (let ((re (concat "\\_<" (regexp-quote opener) "\\_>"))
          (depth 0) indent)
      (while (and (not indent) (re-search-backward re bound t))
        (unless (nth 4 (tlaplus--ppss (point)))
          (cond ((looking-back "\\_<end[ \t]+" (line-beginning-position))
                 (cl-incf depth))
                ((zerop depth) (setq indent (current-indentation)))
                (t (cl-decf depth)))))
      indent)))

(defun tlaplus--pluscal-line-opens-p ()
  "Return non-nil if the current PlusCal line opens a block."
  (save-excursion
    (back-to-indentation)
    (or (looking-at-p
         (rx (or (seq symbol-start (or "begin" "either" "or" "else" "define")
                      symbol-end)
                 (seq (or "variable" "variables") (* blank) line-end)
                 (seq (+ (in "A-Za-z0-9_")) ":" (* blank) line-end))))
        (looking-at-p tlaplus--pluscal-header-re)
        (progn (goto-char (tlaplus--line-code-end))
               (looking-back (rx (or (seq symbol-start
                                          (or "do" "then" "begin" "either"
                                              "else" "or")
                                          symbol-end)
                                     "{"))
                             (line-beginning-position))))))

(defun tlaplus--pluscal-indentation (block)
  "Return the indentation for the current line inside PlusCal BLOCK."
  (save-excursion
    (back-to-indentation)
    (let* ((bound (car block))
           (base (save-excursion (goto-char bound) (current-indentation)))
           (ppss (tlaplus--ppss (point)))
           (prev (save-excursion
                   (and (tlaplus--previous-code-line)
                        (> (point) bound)
                        (cons (current-indentation)
                              (tlaplus--pluscal-line-opens-p))))))
      (cond
       ((looking-at (rx "end" (+ blank) (group (+ (in "a-z")))))
        (or (tlaplus--pluscal-opener-indent (match-string 1) bound) base))
       ((looking-at-p (rx symbol-start "or" symbol-end))
        (or (tlaplus--pluscal-opener-indent "either" bound) base))
       ((looking-at-p (rx symbol-start (or "else" "elsif") symbol-end))
        (or (tlaplus--pluscal-opener-indent "if" bound) base))
       ((looking-at-p (rx symbol-start (or "begin" "variable" "variables")
                          symbol-end))
        (or (tlaplus--pluscal-header-indent bound) base))
       ((looking-at-p tlaplus--pluscal-header-re) base)
       ((and (looking-at-p "}") (nth 1 ppss))
        (save-excursion (goto-char (nth 1 ppss)) (current-indentation)))
       ((null prev) base)
       ((cdr prev) (+ (car prev) tlaplus-indent-offset))
       (t (car prev))))))

(defun tlaplus-calculate-indentation ()
  "Return the column the current line should be indented to, or nil."
  (let ((case-fold-search nil))
    (tlaplus--calculate-indentation)))

(defun tlaplus--calculate-indentation ()
  "Implementation of `tlaplus-calculate-indentation'."
  (save-excursion
    (back-to-indentation)
    (let* ((ppss (tlaplus--ppss (point)))
           (block (tlaplus-pluscal-block-at)))
      (cond
       ;; Leave comment bodies alone.
       ((and (nth 4 ppss) (not (looking-at-p "\\*)"))) nil)
       ((nth 3 ppss) nil)
       ((and block (> (point) (save-excursion
                                (goto-char (car block))
                                (line-end-position))))
        (if (and (cdr block) (>= (point) (cdr block)))
            (save-excursion (goto-char (car block)) (current-column))
          (tlaplus--pluscal-indentation block)))
       ((looking-at-p tlaplus--toplevel-re) 0)
       ;; Closing brackets line up with their opener.
       ((and (looking-at-p "[])}]") (nth 1 ppss))
        (save-excursion (goto-char (nth 1 ppss)) (current-column)))
       ((looking-at-p ">>")
        (or (save-excursion
              (when (search-backward "<<" nil t) (current-column)))
            0))
       ((looking-at (concat "\\(" tlaplus--bullet-re "\\)"))
        (let ((bullet (match-string 1)))
          (or (tlaplus--junction-column bullet)
              (tlaplus--continuation-indentation))))
       ((looking-at-p (rx symbol-start (or "THEN" "ELSE") symbol-end))
        (or (tlaplus--matching-keyword-column '("IF") '("ELSE"))
            (tlaplus--continuation-indentation)))
       ((looking-at-p (rx symbol-start "IN" symbol-end))
        (or (tlaplus--matching-keyword-column '("LET") '("IN"))
            (tlaplus--continuation-indentation)))
       ((looking-at-p (rx "[]"))
        (if-let* ((col (tlaplus--matching-keyword-column '("CASE") '())))
            (+ col 2)
          (tlaplus--continuation-indentation)))
       ((and (looking-at (concat tlaplus--identifier-re
                                 "[ \t]*\\(?:([^)\n]*)\\|\\[[^]\n]*\\]\\)?[ \t]*=="))
             (zerop (nth 0 ppss)))
        ;; A definition: top level unless inside LET.
        (or (tlaplus--let-definition-column) 0))
       (t (tlaplus--continuation-indentation))))))

(defun tlaplus--unit-start ()
  "Return the start of the top-level unit (definition) before point."
  (save-excursion
    (forward-line 0)
    (while (and (not (bobp))
                (not (tlaplus--toplevel-line-p)))
      (forward-line -1))
    (point)))

(defun tlaplus--let-definition-column ()
  "Return the column of definitions in an unclosed LET before point."
  (save-excursion
    (let ((bound (save-excursion (forward-line -1) (tlaplus--unit-start)))
          (depth 0) col)
      (while (and (not col)
                  (re-search-backward (rx symbol-start (or "LET" "IN") symbol-end)
                                      bound t))
        (unless (nth 8 (tlaplus--ppss (point)))
          (cond ((equal (match-string 0) "IN") (cl-incf depth))
                ((zerop depth)
                 (goto-char (match-end 0))
                 (skip-chars-forward " \t")
                 (setq col (if (eolp)
                               (+ (current-indentation) tlaplus-indent-offset)
                             (current-column))))
                (t (cl-decf depth)))))
      col)))

(defun tlaplus--continuation-indentation ()
  "Return the indentation of a line that continues an expression."
  (let ((ppss (save-excursion (back-to-indentation) (tlaplus--ppss (point)))))
    (save-excursion
      (cond
       ((not (tlaplus--previous-code-line)) 0)
       ;; Inside brackets opened after the previous line started.
       ((and (nth 1 ppss)
             (>= (nth 1 ppss) (line-beginning-position)))
        (goto-char (nth 1 ppss))
        (let ((opener-len (if (looking-at-p "\\[\\]\\|<<") 2 1)))
          (forward-char opener-len)
          (skip-chars-forward " \t")
          (if (or (eolp) (looking-at-p "\\\\\\*\\|(\\*"))
              (+ (save-excursion (back-to-indentation) (current-column))
                 tlaplus-indent-offset)
            (current-column))))
       ((tlaplus--line-continues-p)
        (if (and (zerop (current-indentation))
                 (save-excursion
                   (goto-char (tlaplus--line-code-end))
                   (looking-back "==" (line-beginning-position))))
            tlaplus-indent-offset
          (+ (tlaplus--item-text-column)
             (if (save-excursion
                   (goto-char (tlaplus--line-code-end))
                   (looking-back tlaplus--bullet-re (line-beginning-position)))
                 0
               tlaplus-indent-offset))))
       ;; A complete top-level line: the next line starts a new unit.
       ((tlaplus--toplevel-line-p) 0)
       ;; After a junction item, continue at its text.
       ((save-excursion (back-to-indentation)
                        (looking-at-p tlaplus--bullet-re))
        (tlaplus--item-text-column))
       (t (current-indentation))))))

(defun tlaplus-indent-line ()
  "Indent the current line as TLA+ or PlusCal code."
  (interactive)
  (let ((col (tlaplus-calculate-indentation))
        (offset (- (current-column) (current-indentation))))
    (if (null col)
        'noindent
      (indent-line-to (max 0 col))
      (when (> offset 0) (forward-char offset)))))

;;;; Definitions: imenu, xref, eldoc, completion

(defun tlaplus-module-name ()
  "Return the name of the module in the current buffer."
  (let ((case-fold-search nil))
    (tlaplus--module-name)))

(defun tlaplus--module-name ()
  "Implementation of `tlaplus-module-name'."
  (save-excursion
    (goto-char (point-min))
    (if (re-search-forward "^-\\{4,\\}[ \t]*MODULE[ \t]+\\([A-Za-z0-9_]+\\)" nil t)
        (match-string-no-properties 1)
      (and buffer-file-name (file-name-base buffer-file-name)))))

(defun tlaplus--declared-names (end)
  "Return (NAME . POS) for names declared from point up to END.
Names inside parentheses (operator parameter lists) are skipped."
  (let (names)
    (while (re-search-forward (rx symbol-start (group (+ (in "A-Za-z0-9_")))
                                  symbol-end)
                              end t)
      (let ((pos (match-beginning 1)))
        (unless (or (nth 8 (tlaplus--ppss pos))
                    (> (car (tlaplus--ppss pos))
                       (car (save-excursion
                              (tlaplus--ppss (line-beginning-position))))))
          (push (cons (match-string-no-properties 1) pos) names))))
    (nreverse names)))

(defun tlaplus-definitions ()
  "Return the top-level definitions in the buffer.
Each element is (NAME POSITION KIND), where KIND is one of
`operator', `constant', `variable' or `theorem'."
  (save-excursion
    (save-match-data
      (let ((case-fold-search nil) defs)
        (goto-char (point-min))
        (while (re-search-forward
                (concat "\\(?:" tlaplus--definition-re "\\)\\|"
                        "\\(?:" tlaplus--declaration-re "\\)\\|"
                        "\\(?:^\\(?:THEOREM\\|LEMMA\\|PROPOSITION\\|COROLLARY"
                        "\\|AXIOM\\|ASSUME\\)[ \t]+\\([A-Za-z0-9_]+\\)[ \t]*==\\)")
                nil t)
          (let ((beg (match-beginning 0)))
            (unless (nth 8 (tlaplus--ppss beg))
              (cond
               ((match-beginning 1)
                (push (list (match-string-no-properties 1) (match-beginning 1)
                            'operator)
                      defs))
               ((match-beginning 2)
                (let ((kind (if (string-prefix-p "C" (match-string 2))
                                'constant 'variable))
                      (end (save-excursion (goto-char beg)
                                           (tlaplus--declaration-end))))
                  (dolist (n (tlaplus--declared-names end))
                    (push (list (car n) (cdr n) kind) defs))))
               ((match-beginning 3)
                (push (list (match-string-no-properties 3) (match-beginning 3)
                            'theorem)
                      defs))))))
        (nreverse defs)))))

(defun tlaplus-imenu-create-index ()
  "Create an imenu index of the TLA+ definitions in the buffer."
  (let ((groups '((operator . "Definitions") (constant . "Constants")
                  (variable . "Variables") (theorem . "Theorems")))
        index)
    (dolist (def (tlaplus-definitions))
      (let* ((group (alist-get (nth 2 def) groups))
             (cell (assoc group index)))
        (unless cell
          (setq cell (list group))
          (push cell index))
        (setcdr cell (cons (cons (nth 0 def) (nth 1 def)) (cdr cell)))))
    (let ((index (mapcar (lambda (g) (cons (car g) (nreverse (cdr g)))) index)))
      ;; Keep a stable, conventional group order.
      (delq nil (mapcar (lambda (g) (assoc (cdr g) index)) groups)))))

(defun tlaplus--symbol-at-point ()
  "Return the TLA+ identifier at point, or nil."
  (save-excursion
    (skip-chars-backward "A-Za-z0-9_")
    (when (looking-at "[A-Za-z0-9_]+")
      (let ((s (match-string-no-properties 0)))
        (and (string-match-p "[A-Za-z]" s) s)))))

(defun tlaplus--module-files ()
  "Return the .tla files searched for definitions, current file first."
  (let* ((dirs (cons default-directory (tlaplus--library-directories)))
         (files (mapcan (lambda (d)
                          (and (file-directory-p d)
                               (directory-files d t "\\.tla\\'")))
                        dirs)))
    (delete-dups
     (append (and buffer-file-name (list (expand-file-name buffer-file-name)))
             (mapcar #'expand-file-name files)))))

(defun tlaplus--definitions-in-file (file)
  "Return `tlaplus-definitions' for FILE, using its buffer when visited."
  (if-let* ((buf (find-buffer-visiting file)))
      (with-current-buffer buf
        (mapcar (lambda (d) (append d (list file (line-number-at-pos (nth 1 d)))))
                (tlaplus-definitions)))
    (with-temp-buffer
      (insert-file-contents file)
      (set-syntax-table tlaplus-mode-syntax-table)
      (setq-local syntax-propertize-function #'tlaplus-syntax-propertize)
      (mapcar (lambda (d) (append d (list file (line-number-at-pos (nth 1 d)))))
              (tlaplus-definitions)))))

(defun tlaplus-xref-backend ()
  "Return the xref backend for TLA+ buffers."
  'tlaplus)

(cl-defmethod xref-backend-identifier-at-point ((_backend (eql tlaplus)))
  "Return the TLA+ identifier at point."
  (tlaplus--symbol-at-point))

(cl-defmethod xref-backend-identifier-completion-table ((_backend (eql tlaplus)))
  "Return the names defined in the current module and its neighbours."
  (delete-dups
   (mapcar #'car (mapcan #'tlaplus--definitions-in-file (tlaplus--module-files)))))

(cl-defmethod xref-backend-definitions ((_backend (eql tlaplus)) identifier)
  "Return the definitions of IDENTIFIER in nearby TLA+ modules."
  (let (xrefs)
    (dolist (file (tlaplus--module-files))
      (dolist (def (tlaplus--definitions-in-file file))
        (when (equal (nth 0 def) identifier)
          (push (xref-make
                 (format "%s (%s)" identifier (nth 2 def))
                 (xref-make-file-location (nth 3 def) (nth 4 def) 0))
                xrefs))))
    (nreverse xrefs)))

(defun tlaplus--definition-summary (pos)
  "Return a one-line summary of the definition at POS."
  (save-excursion
    (goto-char pos)
    (let ((line (buffer-substring-no-properties (line-beginning-position)
                                                (line-end-position))))
      (string-trim (replace-regexp-in-string "[ \t]+" " " line)))))

(defun tlaplus-type-annotation (pos)
  "Return the Apalache type annotation of the definition at POS, or nil.
The annotation is the last @type in the comments directly above POS
\(or before it on its line)."
  (save-excursion
    (save-match-data
      (goto-char pos)
      (let ((end pos)
            (case-fold-search nil))
        (forward-line 0)
        ;; Climb over the comment lines above.
        (while (and (not (bobp))
                    (save-excursion
                      (forward-line -1)
                      (or (looking-at-p "[ \t]*\\(?:\\\\\\*\\|(\\*\\|\\*)\\)")
                          (nth 4 (tlaplus--ppss (line-end-position))))))
          (forward-line -1))
        (let (type)
          (while (re-search-forward tlaplus--type-annotation-re end t)
            (when (and (nth 4 (tlaplus--ppss (match-beginning 0)))
                       (string-prefix-p "@type:" (match-string 1)))
              (setq type (string-trim (match-string-no-properties 2)))))
          type)))))

(defun tlaplus-eldoc-function (callback &rest _)
  "Report the definition of the identifier at point through CALLBACK.
Its Apalache type annotation, if any, is shown too."
  (when-let* ((name (tlaplus--symbol-at-point))
              (def (assoc name (tlaplus-definitions))))
    (let* ((at-def (= (nth 1 def)
                      (save-excursion (skip-chars-backward "A-Za-z0-9_") (point))))
           (type (tlaplus-type-annotation (nth 1 def)))
           (doc (cond ((and at-def type) (format "%s : %s" name type))
                      (at-def nil)
                      (type (format "%s    : %s" (tlaplus--definition-summary (nth 1 def))
                                    type))
                      (t (tlaplus--definition-summary (nth 1 def))))))
      (when doc
        (funcall callback doc :thing name :face 'font-lock-function-name-face)))))

(defun tlaplus-completion-at-point ()
  "Complete TLA+ keywords, operators and definitions at point."
  (let* ((end (point))
         (beg (save-excursion (skip-chars-backward "A-Za-z0-9_") (point)))
         (backslash (eq (char-before beg) ?\\)))
    (unless (nth 8 (tlaplus--ppss (point)))
      (if backslash
          (list (1- beg) end tlaplus-backslash-operators
                :exclusive 'no
                :annotation-function (lambda (_) " operator"))
        (when (< beg end)
          (let ((defs (tlaplus-definitions)))
            (list beg end
                  (completion-table-dynamic
                   (lambda (_)
                     (delete-dups
                      (append (mapcar #'car defs)
                              tlaplus-keywords tlaplus-proof-keywords
                              tlaplus-constants tlaplus-standard-operators
                              tlaplus-standard-modules))))
                  :exclusive 'no
                  :annotation-function
                  (lambda (c)
                    (if-let* ((d (assoc c defs)))
                        (format " %s" (nth 2 d))
                      (cond ((member c tlaplus-standard-operators) " builtin")
                            ((member c tlaplus-standard-modules) " module")
                            (t " keyword")))))))))))

;;;; Outline

(defun tlaplus-outline-level ()
  "Return the outline level of the heading at point."
  (if (looking-at-p "-\\{4,\\}") 1 2))

;;;; Manual

(declare-function Info-find-file "info" (filename &optional noerror no-pop-to-dir))

;;;###autoload
(defun tlaplus-info (&optional node)
  "Read the tlaplus.el manual, at NODE (a node name) if given.
Uses the manual on Info's path, else the one installed beside the
package (packages not activated by package.el, e.g. from Nix), else
one built in a checkout (`make info')."
  (interactive)
  (require 'info)
  (let* ((lib (locate-library "tlaplus"))
         (dir (and lib (file-name-directory lib)))
         (beside (and dir (expand-file-name "tlaplus.info" dir)))
         (built (and dir (expand-file-name "doc/tlaplus.info" dir)))
         (manual (cond ((Info-find-file "tlaplus" t) "tlaplus")
                       ((and beside (file-exists-p beside)) beside)
                       ((and built (file-exists-p built)) built)
                       (t (user-error "The tlaplus manual is not installed; run `make info' in a checkout")))))
    (info (format "(%s)%s" manual (or node "Top")))))

;;;; Mode definition

(defvar tlaplus-command-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "t") #'tlaplus-test-dwim)
    (define-key map (kbd "m") #'tlaplus-run-model)
    (define-key map (kbd "s") #'tlaplus-run-suite)
    (define-key map (kbd "a") #'tlaplus-check-assertion)
    (define-key map (kbd "r") #'tlaplus-rerun)
    (define-key map (kbd "p") #'tlaplus-pcal-translate)
    (define-key map (kbd "c") #'tlaplus-sany-check)
    (define-key map (kbd "i") #'tlaplus-repl)
    (define-key map (kbd "e") #'tlaplus-tex-buffer)
    (define-key map (kbd "v") #'tlaplus-check-inductive)
    (define-key map (kbd "y") #'tlaplus-apalache-typecheck)
    (define-key map (kbd "d") #'tlaplus-doctor)
    (define-key map (kbd "h") #'tlaplus-info)
    map)
  "Keymap of TLA+ commands, shared by `tlaplus-mode' and `tlaplus-dev-mode'.")
(fset 'tlaplus-command-map tlaplus-command-map)

(defvar tlaplus-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'tlaplus-test-dwim)
    (define-key map (kbd "C-c C-a") #'tlaplus-check-assertion)
    (define-key map (kbd "C-c C-s") #'tlaplus-sany-check)
    (define-key map (kbd "C-c C-p") #'tlaplus-pcal-translate)
    (define-key map (kbd "C-c C-o") #'ff-find-other-file)
    (define-key map (kbd "C-c C-z") #'tlaplus-repl)
    (define-key map (kbd "C-c C-e") #'tlaplus-tex-buffer)
    (define-key map (kbd "C-c C-t") 'tlaplus-command-map)
    map)
  "Keymap for `tlaplus-mode'.")

(easy-menu-define tlaplus-mode-menu tlaplus-mode-map
  "Menu for `tlaplus-mode'."
  '("TLA+"
    ["Check models for this spec" tlaplus-test-dwim]
    ["Run a model..." tlaplus-run-model]
    ["Check an invariant/property..." tlaplus-check-assertion]
    ["Check an inductive invariant (Apalache)..." tlaplus-check-inductive]
    ["Run the project suite" tlaplus-run-suite]
    ["Re-run last check" tlaplus-rerun]
    "---"
    ["Parse with SANY" tlaplus-sany-check]
    ["Type check (Apalache)" tlaplus-apalache-typecheck]
    ["Translate PlusCal" tlaplus-pcal-translate]
    ["Find model/spec" ff-find-other-file]
    ["TLA+ REPL" tlaplus-repl]
    ["Typeset as PDF (TLATeX)" tlaplus-tex-buffer]
    ["Check the installation (doctor)" tlaplus-doctor]
    ["Manual" tlaplus-info]
    "---"
    ["Flymake (SANY)" flymake-mode
     :style toggle :selected (bound-and-true-p flymake-mode)]
    ["Unicode symbols" prettify-symbols-mode
     :style toggle :selected (bound-and-true-p prettify-symbols-mode)]))

(defvar tlaplus-other-file-alist
  '(("\\.tla\\'" (".cfg"))
    ("\\.cfg\\'" (".tla")))
  "`ff-other-file-alist' for TLA+ specs and TLC models.")

(defun tlaplus-mode-common-setup ()
  "Set up the facilities shared by TLA+ major modes."
  (setq-local comment-start "\\* ")
  (setq-local comment-end "")
  (setq-local comment-start-skip "\\(?:(\\*+\\|\\\\\\*+\\)[ \t]*")
  (setq-local comment-end-skip "[ \t]*\\(?:\\*+)\\|$\\)")
  (setq-local comment-use-syntax t)
  (setq-local ff-other-file-alist tlaplus-other-file-alist)
  (setq-local prettify-symbols-alist tlaplus-prettify-symbols-alist)
  (setq-local prettify-symbols-compose-predicate #'tlaplus--prettify-compose-p)
  (add-hook 'xref-backend-functions #'tlaplus-xref-backend nil t)
  (add-hook 'eldoc-documentation-functions #'tlaplus-eldoc-function nil t)
  (add-hook 'completion-at-point-functions #'tlaplus-completion-at-point nil t)
  (when buffer-file-name
    (setq-local compile-command
                (condition-case nil
                    (combine-and-quote-strings
                     (tlaplus-tool-command
                      'tlc (file-name-nondirectory buffer-file-name)))
                  (tlaplus-tool-missing compile-command)))))

;;;###autoload
(define-derived-mode tlaplus-mode prog-mode "TLA+"
  "Major mode for editing TLA+ specifications and PlusCal algorithms.

\\{tlaplus-mode-map}"
  :group 'tlaplus
  :syntax-table tlaplus-mode-syntax-table
  (setq-local syntax-propertize-function #'tlaplus-syntax-propertize)
  (add-hook 'syntax-propertize-extend-region-functions
            #'tlaplus--syntax-propertize-extend-region nil t)
  (setq-local font-lock-defaults '(tlaplus-font-lock-keywords nil nil))
  (setq-local font-lock-multiline t)
  (setq-local indent-line-function #'tlaplus-indent-line)
  (setq-local electric-indent-inhibit nil)
  (setq-local imenu-create-index-function #'tlaplus-imenu-create-index)
  (setq-local outline-regexp
              (concat "-\\{4,\\}\\|" (substring tlaplus--definition-re 1)))
  (setq-local outline-level #'tlaplus-outline-level)
  (tlaplus-mode-common-setup))

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.tla\\'" . tlaplus-mode))

(provide 'tlaplus-mode)
;;; tlaplus-mode.el ends here
