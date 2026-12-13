;;; init.el --- Disposable Emacs for trying tlaplus.el  -*- lexical-binding: t; -*-

;;; Commentary:

;; Used by `nix run .#try'.  `user-emacs-directory' and TMPDIR are a
;; per-session temporary directory the wrapper deletes on exit, so
;; history, caches, TLC's states and TLATeX's style all go with it.  The
;; settings below keep Emacs from writing anything beside the files you
;; open.

;;; Code:

;;;; A low-noise starting point

;; better-defaults: no tool/scroll bars, ido, uniquify, show-paren,
;; save-place, savehist...  Its state files live under
;; `user-emacs-directory', i.e. this session.  Loaded first so the
;; settings below win (it would otherwise enable backups in a directory).
(require 'better-defaults)

;;;; Write nothing beside visited files

(setq make-backup-files nil
      backup-inhibited t
      auto-save-default nil
      auto-save-list-file-prefix nil
      create-lockfiles nil
      ;; Customizations and other state stay in the session directory.
      custom-file (expand-file-name "custom.el" user-emacs-directory)
      ;; Remote files: no TRAMP persistency file either.
      tramp-persistency-file-name nil)

;;;; The package and its integrations

(require 'tlaplus)

;; Packages come from Nix rather than package.el, so add the manual's
;; directory to Info's path: C-h i lists it, and M-x tlaplus-info opens it.
(with-eval-after-load 'info
  (info-initialize)
  (add-to-list 'Info-directory-list
               (file-name-directory (locate-library "tlaplus"))))

(add-hook 'tlaplus-mode-hook #'tlaplus-flymake-setup)
(add-hook 'tlaplus-mode-hook #'tlaplus-apalache-flymake-setup)
(add-hook 'hack-local-variables-hook #'tlaplus-dev-mode-maybe)
(add-hook 'LaTeX-mode-hook #'tlaplus-auctex-setup)
(add-hook 'prog-mode-hook #'eldoc-mode)

;; Tree-sitter highlighting (the grammar is provided by Nix).
(when (treesit-ready-p 'tlaplus t)
  (add-to-list 'major-mode-remap-alist '(tlaplus-mode . tlaplus-ts-mode)))

(defun tlaplus-try--confirm-p (lang _body)
  "Return non-nil to confirm evaluating a LANG block.
The tour's own blocks run without asking; anything else still asks."
  (let ((demo (and (getenv "TLAPLUS_TRY_DIR")
                   (expand-file-name "demo" (getenv "TLAPLUS_TRY_DIR")))))
    (not (and demo buffer-file-name
              (file-in-directory-p buffer-file-name demo)
              (member lang '("tlaplus" "tla" "tlaplus-cfg" "emacs-lisp"))))))

(with-eval-after-load 'org
  (org-babel-do-load-languages 'org-babel-load-languages
                               '((emacs-lisp . t) (tlaplus . t)))
  (setq org-src-fontify-natively t
        org-confirm-babel-evaluate #'tlaplus-try--confirm-p))

;; Wired-up implementation code in the demo is Go; open it in a mode.
(add-to-list 'auto-mode-alist '("\\.go\\'" . prog-mode))

(setq initial-scratch-message
      ";; Disposable Emacs for tlaplus.el: everything is deleted on exit.\n;; M-x tlaplus-doctor checks the provided tools.\n\n")

(add-hook 'emacs-startup-hook
          (lambda ()
            (message "tlaplus.el: disposable session in %s (deleted on exit)"
                     (abbreviate-file-name user-emacs-directory))))

;;; init.el ends here
