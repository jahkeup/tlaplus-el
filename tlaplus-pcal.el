;;; tlaplus-pcal.el --- Translate PlusCal algorithms  -*- lexical-binding: t; -*-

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

;; `tlaplus-pcal-translate' runs the PlusCal translator on the current
;; file and reverts the buffer to show the generated TLA+ between the
;; BEGIN/END TRANSLATION markers.  Translation errors move point to the
;; reported location.

;;; Code:

(require 'tlaplus-core)
(require 'tlaplus-backend)

(defcustom tlaplus-pcal-arguments nil
  "Extra arguments passed to the PlusCal translator, e.g. (\"-termination\")."
  :group 'tlaplus
  :type '(repeat string))

(defcustom tlaplus-pcal-keep-old nil
  "Non-nil means keep the .old backup the translator writes."
  :group 'tlaplus
  :type 'boolean)

(defcustom tlaplus-pcal-write-cfg nil
  "Non-nil means let the translator write a .cfg file.
The translator overwrites any existing model of the same name, so
this is off by default."
  :group 'tlaplus
  :type 'boolean)

(defun tlaplus-pcal-parse-error (output)
  "Return (MESSAGE LINE COLUMN) for a translator error in OUTPUT, or nil.
LINE and COLUMN are nil when the translator gave no location."
  (when (string-match (rx (or "Unrecoverable error:" "Error:") (* (in " \t\n\r"))
                          (group (+? anything))
                          (or (seq (* (in " \t\n\r")) "line " (group (+ digit))
                                   ", column " (group (+ digit)))
                              (seq (* (in " \t\n\r")) eos)))
                      output)
    (list (string-trim
           (replace-regexp-in-string
            "[ \t\n]+" " "
            (replace-regexp-in-string "\\`--[ \t]*" ""
                                      (string-trim (match-string 1 output)))))
          (and (match-string 2 output) (string-to-number (match-string 2 output)))
          (and (match-string 3 output) (string-to-number (match-string 3 output))))))

(defun tlaplus-pcal-command (file &optional translator)
  "Return the command line translating FILE.
TRANSLATOR names the translator, by default `tlaplus-pcal-translator'."
  (tlaplus-translator-command
   (tlaplus-translator-get translator)
   (append (unless tlaplus-pcal-write-cfg '("-nocfg"))
           tlaplus-pcal-arguments
           (list (file-name-nondirectory file)))))

;;;###autoload
(defun tlaplus-pcal-translate ()
  "Translate the PlusCal algorithm in the current file to TLA+.
The buffer is saved first and reverted afterwards, keeping point."
  (interactive)
  (unless buffer-file-name (user-error "Buffer is not visiting a file"))
  (when (buffer-modified-p) (save-buffer))
  (let* ((file buffer-file-name)
         (default-directory (file-name-directory file))
         (process-environment (tlaplus-process-environment))
         (cmd (tlaplus-pcal-command file))
         (out (get-buffer-create " *tlaplus-pcal*"))
         (line (line-number-at-pos))
         (col (current-column))
         (start (window-start))
         code output)
    (tlaplus--with-environment out
      (setq default-directory (file-name-directory file))
      (erase-buffer)
      (setq code (apply #'process-file (car cmd) nil t nil (cdr cmd)))
      (setq output (buffer-string)))
    (unless tlaplus-pcal-keep-old
      (let ((old (concat (file-name-sans-extension file) ".old")))
        (when (file-exists-p old) (delete-file old))))
    (if (eql code 0)
        (progn
          (revert-buffer t t t)
          (goto-char (point-min))
          (forward-line (1- line))
          (move-to-column col)
          (when (eq (window-buffer) (current-buffer))
            (set-window-start nil (min start (point-max))))
          (message "PlusCal translation completed"))
      (pcase-let ((`(,msg ,eline ,ecol) (or (tlaplus-pcal-parse-error output)
                                            (list (string-trim output) nil nil))))
        (when eline
          (goto-char (point-min))
          (forward-line (1- eline))
          (move-to-column (max 0 (1- (or ecol 1)))))
        (user-error "PlusCal: %s" msg)))))

(provide 'tlaplus-pcal)
;;; tlaplus-pcal.el ends here
