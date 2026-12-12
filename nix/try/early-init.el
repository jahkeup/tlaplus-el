;;; early-init.el --- Disposable Emacs for trying tlaplus.el  -*- lexical-binding: t; -*-

;;; Commentary:

;; Used by `nix run .#try'.  Packages come from Nix, not package.el.

;;; Code:

(setq package-enable-at-startup nil
      inhibit-startup-screen t)

;;; early-init.el ends here
