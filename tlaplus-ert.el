;;; tlaplus-ert.el --- Check TLA+ models from ERT  -*- lexical-binding: t; -*-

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

;; Bridge TLA+ model checking into ERT, Emacs' built-in test framework:
;;
;;   (tlaplus-ert-deftest counter-is-bounded
;;     :spec "specs/Counter.tla" :config "specs/Counter.cfg")
;;
;;   (tlaplus-ert-deftest broken-model-is-caught
;;     :config "specs/Broken.cfg" :expect fail
;;     :message "Invariant Small is violated")
;;
;; Relative paths are resolved against the file defining the test.
;; Tests are skipped when TLC is unavailable.
;;
;; `tlaplus-ert-run-suite' defines one test per model of the current
;; project's suite (see `tlaplus-project-models') and runs them with
;; `ert', so the suite can be driven like any other ERT selection.

;;; Code:

(require 'ert)
(require 'tlaplus-core)
(require 'tlaplus-tlc)
(require 'tlaplus-project)

(defun tlaplus-ert-check (model &optional expect message checker)
  "Check MODEL and fail the current ERT test if the result is unexpected.
EXPECT is the expected status (`pass' by default, `fail' or `error').
MESSAGE, when non-nil, is a regexp the result message must match.
CHECKER names the checker for a MODEL naming none (default:
`tlaplus-checker').  The test is skipped when the checker's tool is
not available."
  (unless (tlaplus-model-command model)
    (let ((tool (tlaplus-checker-tool (tlaplus-model-checker-object model checker))))
      (unless (tlaplus-tool-available-p tool)
        (ert-skip (format "%s is not available" tool)))))
  (let ((result (tlaplus-tlc-run-sync model checker))
        (expect (or expect 'pass)))
    (unless (eq (tlaplus-result-status result) expect)
      (ert-fail (list (format "Model %s: expected %s, got %s"
                              (tlaplus-model-display-name model) expect
                              (tlaplus-result-status result))
                      :message (tlaplus-result-message result)
                      :exit-code (tlaplus-result-exit-code result))))
    (when (and message
               (not (string-match-p message (or (tlaplus-result-message result) ""))))
      (ert-fail (list (format "Model %s: message does not match %S"
                              (tlaplus-model-display-name model) message)
                      :message (tlaplus-result-message result))))
    result))

;;;###autoload
(defmacro tlaplus-ert-deftest (name &rest props)
  "Define an ERT test NAME checking a TLA+ model.
PROPS is a plist using the keys of `tlaplus-models' plists (:spec,
:config, :args, :command, :directory) plus:

  :expect   expected status, `pass' (default), `fail' or `error'
  :message  regexp the result message must match
  :tags     ERT tags (the tag `tlaplus' is always added)
  :root     directory relative paths are resolved against (default:
            the directory of the file containing the definition)"
  (declare (indent 1) (debug (&define name [&rest keywordp form])))
  (let* ((file (macroexp-file-name))
         (root (or (plist-get props :root)
                   (and file (file-name-directory file))))
         (expect (plist-get props :expect))
         (message (plist-get props :message))
         (tags (plist-get props :tags))
         (entry (cl-loop for (k v) on props by #'cddr
                         unless (memq k '(:expect :message :tags :root))
                         append (list k v))))
    `(ert-deftest ,name ()
       ,(format "Check the TLA+ model %S." entry)
       :tags '(tlaplus ,@tags)
       (tlaplus-ert-check
        (tlaplus--model-from-plist ',entry (or ,root default-directory))
        ',expect ,message))))

(defun tlaplus-ert--test-symbol (model)
  "Return the ERT test name for suite MODEL."
  (intern (concat "tlaplus-suite/"
                  (replace-regexp-in-string "[^A-Za-z0-9_/#.-]" "_"
                                            (tlaplus-model-display-name model)))))

(defun tlaplus-ert-define-suite (&optional root checker)
  "Define an ERT test for each model of the project suite at ROOT.
CHECKER names the checker for models naming none.  Return the list of
test names."
  (mapcar (lambda (model)
            (let ((sym (tlaplus-ert--test-symbol model)))
              (ert-set-test sym (make-ert-test
                                 :name sym
                                 :documentation (format "Check TLA+ model %s."
                                                        (tlaplus-model-display-name model))
                                 :tags '(tlaplus tlaplus-suite)
                                 :body (lambda ()
                                         (tlaplus-ert-check model nil nil checker))))
              sym))
          (tlaplus-project-models root)))

;;;###autoload
(defun tlaplus-ert-run-suite (&optional checker)
  "Run every model of the project's TLA+ suite with ERT.
With a prefix argument, read the CHECKER to use."
  (interactive (list (and current-prefix-arg (tlaplus-read-checker))))
  (let ((tests (or (tlaplus-ert-define-suite nil checker)
                   (user-error "No TLA+ models found"))))
    (ert `(member ,@tests))))

(provide 'tlaplus-ert)
;;; tlaplus-ert.el ends here
