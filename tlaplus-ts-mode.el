;;; tlaplus-ts-mode.el --- Tree-sitter support for TLA+  -*- lexical-binding: t; -*-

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

;; `tlaplus-ts-mode' uses the tree-sitter-tlaplus grammar (which also
;; parses PlusCal) for font-lock, imenu and defun navigation, and keeps
;; everything else from `tlaplus-mode' (indentation, completion, xref,
;; the commands and their keymap).
;;
;; Install the grammar with \\[treesit-install-language-grammar] RET
;; tlaplus, or from Nix (`tree-sitter-grammars.tree-sitter-tlaplus'),
;; then prefer the mode with:
;;
;;   (add-to-list 'major-mode-remap-alist '(tlaplus-mode . tlaplus-ts-mode))

;;; Code:

(require 'treesit)
(require 'tlaplus-mode)

(declare-function treesit-parser-create "treesit.c")
(declare-function treesit-node-child-by-field-name "treesit.c")
(declare-function treesit-node-type "treesit.c")

(add-to-list 'treesit-language-source-alist
             '(tlaplus "https://github.com/tlaplus-community/tree-sitter-tlaplus"))

(defconst tlaplus-ts--keywords
  '("ACTION" "ASSUME" "ASSUMPTION" "AXIOM" "BY" "CASE" "CHOOSE" "CONSTANT"
    "CONSTANTS" "COROLLARY" "DEF" "DEFINE" "DEFS" "ELSE" "EXCEPT" "EXTENDS"
    "HAVE" "HIDE" "IF" "IN" "INSTANCE" "LAMBDA" "LEMMA" "LET" "LOCAL"
    "MODULE" "NEW" "OBVIOUS" "OMITTED" "ONLY" "OTHER" "PICK" "PROOF"
    "PROPOSITION" "PROVE" "QED" "RECURSIVE" "SF_" "STATE" "SUFFICES" "TAKE"
    "TEMPORAL" "THEN" "THEOREM" "USE" "VARIABLE" "VARIABLES" "WF_" "WITH"
    "WITNESS")
  "TLA+ keyword tokens of the tree-sitter-tlaplus grammar.")

(defconst tlaplus-ts--pluscal-keywords
  '("algorithm" "assert" "await" "begin" "call" "define" "either" "else"
    "elsif" "end" "fair" "goto" "if" "macro" "or" "print" "procedure"
    "process" "variable" "variables" "when" "while" "with" "do" "then")
  "PlusCal keyword tokens of the tree-sitter-tlaplus grammar.")

(defun tlaplus-ts-font-lock-settings ()
  "Return the tree-sitter font-lock settings for `tlaplus-ts-mode'.
Built on demand because the queries are compiled against the grammar."
  (treesit-font-lock-rules
   :language 'tlaplus
   :feature 'comment
   ;; Only the text of block comments: the grammar parses PlusCal
   ;; algorithms inside "(* ... *)" and those must stay code.
   '([(comment) (block_comment_text)] @font-lock-comment-face
     (block_comment ["(*" "*)"] @font-lock-comment-delimiter-face))

   :language 'tlaplus
   :feature 'keyword
   `([,@tlaplus-ts--keywords ,@tlaplus-ts--pluscal-keywords
      (forall) (exists) (temporal_forall) (temporal_exists) (def_eq)
      (set_in) (gets) (case_arrow) (case_box) (maps_to) (all_map_to)
      (assign) (label_as) (address) (pcal_algorithm_start) (pcal_end_either)
      (pcal_end_if) (pcal_end_while) (pcal_end_with) (pcal_return) (pcal_skip)]
     @font-lock-keyword-face)

   :language 'tlaplus
   :feature 'string
   '((string) @font-lock-string-face
     (escape_char) @font-lock-escape-face)

   :language 'tlaplus
   :feature 'type
   '([(boolean_set) (int_number_set) (nat_number_set) (real_number_set)
      (string_set)]
     @font-lock-type-face
     (module name: (_) @font-lock-type-face)
     (extends (identifier_ref) @font-lock-type-face)
     (instance (identifier_ref) @font-lock-type-face)
     (pcal_algorithm name: (identifier) @font-lock-type-face))

   :language 'tlaplus
   :feature 'definition
   '((operator_definition name: (_) @font-lock-function-name-face)
     (function_definition name: (identifier) @font-lock-function-name-face)
     (module_definition name: (_) @font-lock-function-name-face)
     (theorem name: (identifier) @font-lock-function-name-face)
     (pcal_proc_decl name: (identifier) @font-lock-function-name-face)
     (pcal_macro_decl name: (identifier) @font-lock-function-name-face)
     (pcal_process name: (identifier) @font-lock-function-name-face))

   :language 'tlaplus
   :feature 'variable
   '((variable_declaration (identifier) @font-lock-variable-name-face)
     (constant_declaration (identifier) @font-lock-variable-name-face)
     (constant_declaration (operator_declaration name: (_)
                                                 @font-lock-variable-name-face))
     (pcal_var_decl (identifier) @font-lock-variable-name-face))

   :language 'tlaplus
   :feature 'number
   '([(nat_number) (real_number) (binary_number) (octal_number) (hex_number)]
     @font-lock-number-face
     (boolean) @font-lock-constant-face)

   :language 'tlaplus
   :feature 'label
   '((label name: (_) @font-lock-constant-face)
     (_ label: (identifier) @font-lock-constant-face)
     (proof_step_id) @font-lock-constant-face
     (proof_step_ref) @font-lock-constant-face
     (pcal_goto statement: (identifier) @font-lock-constant-face))

   :language 'tlaplus
   :feature 'operator
   '([(bullet_conj) (bullet_disj)] @font-lock-operator-face
     [(prefix_op_symbol) (infix_op_symbol) (postfix_op_symbol)]
     @font-lock-builtin-face)

   :language 'tlaplus
   :feature 'bracket
   '([(langle_bracket) (rangle_bracket) (rangle_bracket_sub)
      "{" "}" "[" "]" "]_" "(" ")"]
     @font-lock-bracket-face)))

(defconst tlaplus-ts--defun-types
  '("operator_definition" "function_definition" "module_definition"
    "theorem" "pcal_proc_decl" "pcal_macro_decl" "pcal_process")
  "Node types treated as definitions.")

(defun tlaplus-ts-defun-name (node)
  "Return the name defined by NODE, or nil."
  (when (member (treesit-node-type node) tlaplus-ts--defun-types)
    (when-let* ((name (treesit-node-child-by-field-name node "name")))
      (treesit-node-text name t))))

;;;###autoload
(define-derived-mode tlaplus-ts-mode tlaplus-mode "TLA+[ts]"
  "Major mode for TLA+ and PlusCal using tree-sitter for highlighting.
Falls back to plain `tlaplus-mode' behaviour when the grammar is not
installed.

\\{tlaplus-mode-map}"
  :group 'tlaplus
  (when (treesit-ready-p 'tlaplus)
    (treesit-parser-create 'tlaplus)
    (setq-local treesit-font-lock-settings (tlaplus-ts-font-lock-settings))
    (setq-local treesit-font-lock-feature-list
                '((comment definition)
                  (keyword string type)
                  (number variable label operator)
                  (bracket)))
    (setq-local treesit-defun-type-regexp
                (regexp-opt tlaplus-ts--defun-types 'symbols))
    (setq-local treesit-defun-name-function #'tlaplus-ts-defun-name)
    (setq-local treesit-simple-imenu-settings
                '(("Definitions" "\\`\\(?:operator\\|function\\|module\\)_definition\\'"
                   nil nil)
                  ("Theorems" "\\`theorem\\'" nil nil)
                  ("PlusCal" "\\`pcal_\\(?:proc_decl\\|macro_decl\\|process\\)\\'"
                   nil nil)))
    (treesit-major-mode-setup)
    ;; Keep the junction-list aware indentation of `tlaplus-mode'.
    (setq-local indent-line-function #'tlaplus-indent-line)))

(provide 'tlaplus-ts-mode)
;;; tlaplus-ts-mode.el ends here
