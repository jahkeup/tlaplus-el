;;; tlaplus.el --- TLA+ and PlusCal editing, checking and model running  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Jacob Vallejo

;; Author: Jacob Vallejo <jake@jahkeup.com>
;; Assisted-by: Claude Code:claude-opus-5-5
;; Maintainer: Jacob Vallejo <jake@jahkeup.com>
;; URL: https://github.com/jahkeup/tlaplus-el
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1"))
;; Keywords: languages, tools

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

;; Support for writing TLA+ specifications next to the code that
;; implements them, built on Emacs' own facilities:
;;
;; - `tlaplus-mode' for .tla files: font-lock (including PlusCal
;;   algorithms), indentation of conjunction/disjunction lists, imenu,
;;   xref, eldoc, completion-at-point and Unicode `prettify-symbols-mode'.
;; - `tlaplus-ts-mode', a tree-sitter variant when the tlaplus grammar is
;;   installed.
;; - `tlaplus-cfg-mode' for TLC model configuration files.
;; - A Flymake backend that runs the SANY parser.
;; - Running TLC on one model, on a single invariant or property (an
;;   "assertion"), or on the whole project suite, with results in a
;;   `compilation-mode' buffer.
;; - `tlaplus-dev-mode', a minor mode for implementation buffers that
;;   runs the models wired up to them (or the whole suite otherwise).
;; - PlusCal translation and an ERT bridge for model checks.
;;
;; The TLA+ tools are located via `tlaplus-tools-jar' or the programs in
;; `tlaplus-tool-programs' (as installed by the nixpkgs `tlaplus18'
;; package), including those a per-project environment such as direnv
;; provides.  Running them through Nix is opt-in (see `tlaplus-use-nix').

;;; Code:

;; Everything is autoloaded, so requiring this file is optional; doing
;; so loads the whole package eagerly.  The ERT, Org Babel (ob-tlaplus)
;; and AUCTeX (tlaplus-auctex) integrations are left to their autoloads,
;; so `ert', Org and AUCTeX are not pulled into every session.

(require 'tlaplus-core)
(require 'tlaplus-backend)
(require 'tlaplus-mode)
(require 'tlaplus-cfg-mode)
(require 'tlaplus-flymake)
(require 'tlaplus-tlc)
(require 'tlaplus-pcal)
(require 'tlaplus-tex)
(require 'tlaplus-apalache)
(require 'tlaplus-doctor)
(require 'tlaplus-project)
(require 'tlaplus-ts-mode)

(provide 'tlaplus)

;;; tlaplus.el ends here
