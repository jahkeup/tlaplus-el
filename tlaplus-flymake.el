;;; tlaplus-flymake.el --- Flymake backend for TLA+ using SANY  -*- lexical-binding: t; -*-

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

;; `tlaplus-flymake' checks the buffer with the SANY parser.  The buffer
;; contents are written to a temporary directory under the module's
;; name, and the original directory is put on the TLA-Library path so
;; sibling modules still resolve.  Errors in other modules are reported
;; against those files (see `flymake-show-project-diagnostics') and
;; summarised at the EXTENDS/INSTANCE line that pulls them in.
;;
;; Enable it with:
;;
;;   (add-hook 'tlaplus-mode-hook #'tlaplus-flymake-setup)

;;; Code:

(require 'tlaplus-core)
(require 'tlaplus-backend)
(require 'flymake)

(declare-function tlaplus-module-name "tlaplus-mode")

(defvar-local tlaplus-flymake--process nil
  "The SANY process of the running Flymake check.")

;;;; Parsing SANY output

(defconst tlaplus-flymake--location-re
  (rx bol "line " (group (+ digit)) ", col " (group (+ digit))
      " to line " (group (+ digit)) ", col " (group (+ digit))
      " of module " (group (+ (in "A-Za-z0-9_"))) (* blank) eol)
  "Regexp matching a SANY semantic error location.")

(defun tlaplus-flymake-parse (output module)
  "Parse SANY OUTPUT for MODULE into a list of diagnostic plists.
Each plist has :type (`:error' or `:warning'), :module, :file (when
known), :line, :col, :end-line, :end-col and :message.  When the
location is unknown, :line is nil and :search may name a module whose
import should carry the diagnostic."
  (let ((files nil) (diags nil) (kind :error) (parsing nil))
    (with-temp-buffer
      (insert output)
      (goto-char (point-min))
      (while (not (eobp))
        (cond
         ((looking-at "^Parsing file \\([^ \n]+\\)")
          (let ((file (match-string 1)))
            (setq parsing (file-name-base file))
            (push (cons parsing file) files)))
         ((looking-at "^\\*\\*\\* Errors: ") (setq kind :error))
         ((looking-at "^\\*\\*\\* Warnings: ") (setq kind :warning))
         ((looking-at (rx bol (group (or "Encountered" "Lexical error") (*? nonl))
                          "at line " (group (+ digit)) ", column "
                          (group (+ digit)) (* nonl)))
          (let ((line (string-to-number (match-string 2)))
                (col (string-to-number (match-string 3))))
            (push (list :type :error :module (or parsing module)
                        :line line :col col :end-line line :end-col col
                        :message (string-trim (match-string 0)))
                  diags)))
         ((looking-at tlaplus-flymake--location-re)
          (let ((loc (mapcar (lambda (i) (string-to-number (match-string i)))
                             '(1 2 3 4)))
                (mod (match-string 5)))
            (forward-line 1)
            (skip-chars-forward "\n")
            (let ((start (point)))
              (if (re-search-forward "\n[ \t]*\n" nil 'move)
                  (goto-char (match-beginning 0))
                (goto-char (point-max)))
              (push (list :type kind :module mod
                          :line (nth 0 loc) :col (nth 1 loc)
                          :end-line (nth 2 loc) :end-col (nth 3 loc)
                          :message (replace-regexp-in-string
                                    "[ \t]*\n[ \t]*" " "
                                    (string-trim
                                     (buffer-substring-no-properties start (point)))))
                    diags))))
         ((looking-at "^Cannot find source file for module \\([A-Za-z0-9_]+\\).*$")
          (push (list :type :error :module module :line nil
                      :search (match-string 1)
                      :message (match-string 0))
                diags)))
        (forward-line 1))
      ;; A fatal failure we could not locate more precisely.
      (goto-char (point-min))
      (when (and (null diags)
                 (re-search-forward "^Could not parse module .*$" nil t))
        (push (list :type :error :module module :line nil
                    :message (match-string 0))
              diags)))
    (let ((seen nil) (result nil))
      (dolist (d (nreverse diags))
        (unless (member d seen)
          (push (copy-sequence d) seen)
          (when-let* ((file (alist-get (plist-get d :module) files nil nil #'equal)))
            (setq d (plist-put d :file file)))
          (push d result)))
      (nreverse result))))

;;;; Synchronous runs

(defun tlaplus-parser-run-sync (parser file &optional extra-dirs)
  "Run PARSER on FILE synchronously in FILE's directory.
EXTRA-DIRS are module directories besides `tlaplus-library-path'.
Return (EXIT-CODE . REPORT), the report being the stream PARSER writes
it to."
  (let* ((dir (file-name-directory (expand-file-name file)))
         (default-directory dir)
         (invocation (tlaplus-parser-invocation parser (file-name-nondirectory file)
                                                dir extra-dirs))
         (stderr-p (eq (tlaplus-parser-stream parser) 'stderr))
         (stderr (and stderr-p (make-temp-file "tlaplus-parse-stderr-"))))
    (unwind-protect
        (tlaplus--with-temp-buffer
          (setq default-directory dir)
          (let* ((process-environment (cdr invocation))
                 (code (apply #'process-file (car (car invocation)) nil
                              (if stderr-p (list nil stderr) t)
                              nil (cdr (car invocation)))))
            (cons code
                  (if stderr-p
                      (with-temp-buffer (insert-file-contents stderr) (buffer-string))
                    (buffer-string)))))
      (when stderr (delete-file stderr)))))

;;;; Backend

(defun tlaplus-flymake--region (line col end-line end-col)
  "Return (BEG . END) in the current buffer for a SANY location.
LINE, COL, END-LINE and END-COL are 1-based and inclusive."
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (forward-line (1- line))
      (let ((beg (min (line-end-position)
                      (+ (line-beginning-position) (max 0 (1- col))))))
        (goto-char (point-min))
        (forward-line (1- (or end-line line)))
        (let ((end (min (line-end-position)
                        (+ (line-beginning-position) (or end-col col)))))
          (if (<= end beg)
              (or (flymake-diag-region (current-buffer) line col)
                  (cons beg (min (point-max) (1+ beg))))
            (cons beg end)))))))

(defun tlaplus-flymake--import-region (module)
  "Return the region naming MODULE in an import clause, or nil."
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (let ((case-fold-search nil) found)
        (while (and (not found)
                    (re-search-forward (concat "\\_<" (regexp-quote module) "\\_>")
                                       nil t))
          (let ((region (cons (match-beginning 0) (match-end 0))))
            (when (save-excursion
                    (re-search-backward "\\_<\\(EXTENDS\\|INSTANCE\\)\\_>"
                                        (line-beginning-position -2) t))
              (setq found region))))
        found))))

(defun tlaplus-flymake--diagnostics (source diags module)
  "Convert parsed DIAGS for MODULE into Flymake diagnostics in SOURCE."
  (with-current-buffer source
    (let (result)
      (dolist (d diags)
        (let ((mod (plist-get d :module))
              (msg (plist-get d :message))
              (type (plist-get d :type)))
          (cond
           ((and (equal mod module) (plist-get d :line))
            (let ((r (tlaplus-flymake--region
                      (plist-get d :line) (plist-get d :col)
                      (plist-get d :end-line) (plist-get d :end-col))))
              (push (flymake-make-diagnostic source (car r) (cdr r) type msg)
                    result)))
           ((equal mod module)
            (let ((r (or (and (plist-get d :search)
                              (tlaplus-flymake--import-region (plist-get d :search)))
                         (flymake-diag-region source 1))))
              (push (flymake-make-diagnostic source (car r) (cdr r) type msg)
                    result)))
           (t
            ;; Problem in an imported module: report it there and here.
            (when-let* ((file (plist-get d :file))
                        ((file-exists-p file))
                        (line (plist-get d :line)))
              (push (flymake-make-diagnostic
                     file (cons line (plist-get d :col))
                     nil type msg)
                    result))
            (let ((r (or (tlaplus-flymake--import-region mod)
                         (flymake-diag-region source 1))))
              (push (flymake-make-diagnostic
                     source (car r) (cdr r) type
                     (format "In module %s: %s" mod msg))
                    result))))))
      (nreverse result))))

(defun tlaplus-flymake--drain (buffer)
  "Wait briefly for the pipe feeding BUFFER, if any, to deliver its output.
A separate stderr pipe can still hold data when the process sentinel runs."
  (when-let* ((pipe (and buffer (get-buffer-process buffer))))
    (let ((deadline (+ (float-time) 2)))
      (while (and (process-live-p pipe) (< (float-time) deadline))
        (accept-process-output pipe 0.05)))))

(defun tlaplus-flymake (report-fn &rest _args)
  "Flymake backend checking TLA+ buffers, reporting to REPORT-FN.
The parser is the one `tlaplus-parser' selects, SANY by default."
  (when (process-live-p tlaplus-flymake--process)
    (kill-process tlaplus-flymake--process))
  (let* ((source (current-buffer))
         (module (or (tlaplus-module-name) "Spec"))
         (origin (and buffer-file-name (file-name-directory buffer-file-name)))
         (file-name (concat module ".tla"))
         (parser (tlaplus-parser-get))
         ;; Resolve the tools from the buffer's own directory, before
         ;; switching to the temporary one.  The buffer's directory is a
         ;; module directory, so sibling modules resolve.
         (invocation
          (condition-case err
              (tlaplus-parser-invocation parser file-name origin
                                         (and origin (list origin)))
            (tlaplus-tool-missing
             (error "TLA+ parser %s is not available (%s); see `tlaplus-parser'"
                    (tlaplus-parser-name parser) (error-message-string err)))))
         (command (car invocation))
         (process-environment (cdr invocation))
         (report-stream (and (eq (tlaplus-parser-stream parser) 'stderr)
                             (generate-new-buffer " *tlaplus-flymake-stderr*")))
         ;; Next to the file's host, so remote buffers are checked remotely.
         (tmpdir (make-nearby-temp-file "tlaplus-flymake-" t))
         (default-directory (file-name-as-directory tmpdir)))
    (condition-case err
        (progn
          (save-restriction
            (widen)
            (let ((coding-system-for-write 'utf-8-unix))
              (write-region nil nil (expand-file-name file-name tmpdir) nil 'silent)))
          (setq tlaplus-flymake--process
                (make-process
                 :name "tlaplus-flymake"
                 :noquery t
                 :connection-type 'pipe
                 :file-handler t
                 :buffer (generate-new-buffer " *tlaplus-flymake*")
                 :stderr report-stream
                 :command command
                 :sentinel
                 (lambda (proc _event)
                   (when (memq (process-status proc) '(exit signal))
                     (unwind-protect
                         (when (and (buffer-live-p source)
                                    (eq proc (buffer-local-value
                                              'tlaplus-flymake--process source)))
                           (tlaplus-flymake--drain report-stream)
                           (let ((output (with-current-buffer
                                             (or report-stream (process-buffer proc))
                                           (buffer-string))))
                             (funcall report-fn
                                      (tlaplus-flymake--diagnostics
                                       source (tlaplus-flymake-parse output module)
                                       module))))
                       (kill-buffer (process-buffer proc))
                       (when (buffer-live-p report-stream)
                         (kill-buffer report-stream))
                       (delete-directory tmpdir t)))))))
      (error
       (ignore-errors (delete-directory tmpdir t))
       (when (buffer-live-p report-stream) (kill-buffer report-stream))
       (signal (car err) (cdr err))))))

;;;###autoload
(defun tlaplus-flymake-setup ()
  "Enable the SANY Flymake backend in the current buffer."
  (add-hook 'flymake-diagnostic-functions #'tlaplus-flymake nil t)
  (flymake-mode 1))

(provide 'tlaplus-flymake)
;;; tlaplus-flymake.el ends here
