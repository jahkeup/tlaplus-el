;;; tlaplus-info-test.el --- Tests for the manual  -*- lexical-binding: t; -*-

;;; Commentary:

;; The manual must describe the package as it is: everything it indexes
;; exists and the keys it lists are bound.  Opening it needs the built
;; manual (make info); the rest only reads the Texinfo source.

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus)
(require 'ob-tlaplus)
(require 'tlaplus-ert)
(require 'info)

(defconst tlaplus-info-test-texi
  (expand-file-name "../doc/tlaplus.texi" tlaplus-test-directory)
  "The manual's source.")

(defun tlaplus-info-test--index (command)
  "Return the names of the manual's @COMMAND (findex, vindex) entries."
  (with-temp-buffer
    (insert-file-contents tlaplus-info-test-texi)
    (let (names)
      (while (re-search-forward (format "^@%s \\([^ \n]+\\)" command) nil t)
        (push (match-string 1) names))
      (nreverse names))))

(ert-deftest tlaplus-info-test-documented-functions-exist ()
  (let ((names (tlaplus-info-test--index "findex")))
    (should (> (length names) 20))
    (dolist (name names)
      (should (fboundp (intern name))))))

(ert-deftest tlaplus-info-test-documented-variables-exist ()
  (let ((names (tlaplus-info-test--index "vindex")))
    (should (> (length names) 10))
    (dolist (name names)
      (should (boundp (intern name))))))

(ert-deftest tlaplus-info-test-command-map-keys ()
  ;; As listed in the manual's "TLA+ buffers" section.
  (pcase-dolist (`(,key . ,command)
                 '(("t" . tlaplus-test-dwim) ("m" . tlaplus-run-model)
                   ("s" . tlaplus-run-suite) ("a" . tlaplus-check-assertion)
                   ("r" . tlaplus-rerun) ("c" . tlaplus-sany-check)
                   ("p" . tlaplus-pcal-translate) ("i" . tlaplus-repl)
                   ("e" . tlaplus-tex-buffer) ("v" . tlaplus-check-inductive)
                   ("y" . tlaplus-apalache-typecheck) ("d" . tlaplus-doctor)
                   ("h" . tlaplus-info)))
    (should (eq (lookup-key tlaplus-command-map (kbd key)) command)))
  (with-temp-buffer
    (tlaplus-mode)
    (pcase-dolist (`(,key . ,command)
                   '(("C-c C-c" . tlaplus-test-dwim) ("C-c C-a" . tlaplus-check-assertion)
                     ("C-c C-s" . tlaplus-sany-check) ("C-c C-p" . tlaplus-pcal-translate)
                     ("C-c C-o" . ff-find-other-file) ("C-c C-e" . tlaplus-tex-buffer)
                     ("C-c C-z" . tlaplus-repl)))
      (should (eq (key-binding (kbd key)) command)))))

(ert-deftest tlaplus-info-test-opens ()
  (let ((info (expand-file-name "../doc/tlaplus.info" tlaplus-test-directory)))
    (skip-unless (or (Info-find-file "tlaplus" t) (file-exists-p info)))
    (save-window-excursion
      (tlaplus-info)
      (with-current-buffer "*info*"
        (should (equal Info-current-node "Top"))
        (dolist (node '("Getting started" "Checking" "Apalache" "Org" "Resources" "Index"))
          (Info-goto-node node)
          (should (equal Info-current-node node)))
        (Info-index "tlaplus-doctor")
        (should (equal Info-current-node "Troubleshooting")))
      (kill-buffer "*info*"))))

(provide 'tlaplus-info-test)
;;; tlaplus-info-test.el ends here
