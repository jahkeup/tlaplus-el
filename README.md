# tlaplus.el

Emacs support for writing [TLA+](https://lamport.azurewebsites.net/tla/tla.html)
specifications next to the code that implements them: editing TLA+ and
PlusCal, checking with SANY as you type, and running TLC models as a test
suite from spec, model *and* implementation buffers.

It builds on Emacs' own facilities (`prog-mode`, `syntax-propertize`,
`compilation-mode`, Flymake, `project.el`, xref, eldoc, imenu,
`completion-at-point`, `prettify-symbols-mode`, tree-sitter, ERT) instead of
replacing them. Requires Emacs 30.1 or newer.

## Features

| | |
|---|---|
| `tlaplus-mode` | `.tla` files: font-lock for TLA+, TLAPS proofs and PlusCal (algorithms inside `(* --algorithm … *)` are treated as code, not comment); indentation of `/\` / `\/` junction lists, `IF/THEN/ELSE`, `LET/IN`, `CASE`, brackets and PlusCal blocks; imenu, outline, xref across sibling modules, eldoc, completion; Unicode via `prettify-symbols-mode`. |
| `tlaplus-ts-mode` | Same, with highlighting, imenu and defun navigation from the [tree-sitter-tlaplus](https://github.com/tlaplus-community/tree-sitter-tlaplus) grammar. |
| `tlaplus-cfg-mode` | TLC model files (`.cfg`), selected only when the file really is a TLC model. Completes the spec's definitions. |
| Flymake | `tlaplus-flymake` parses unsaved buffers with SANY and reports errors and warnings, including problems in imported modules. |
| TLC | Run one model, one invariant/property of a model, or the whole project suite. Output is in a `compilation-mode` buffer, so `next-error` visits trace states and error locations. Each run ends with a PASS/FAIL summary. |
| Implementation wiring | `tlaplus-dev-mode` and `tlaplus-model:` annotations run the models relevant to the code you're editing, falling back to the whole suite. |
| PlusCal | `tlaplus-pcal-translate` translates in place and jumps to translation errors. |
| ERT | `tlaplus-ert-deftest` and `tlaplus-ert-run-suite` run model checks as ERT tests. |
| Tools | The TLA+ tools are found as installed programs (`tlc`, `tlasany`, `pcal`, … as packaged by nixpkgs' `tlaplus18`), from an explicit `tla2tools.jar`, or are fetched on demand with `nix shell`. |

## Installation

From MELPA:

```elisp
(use-package tlaplus
  :ensure t
  :hook ((tlaplus-mode . tlaplus-flymake-setup)
         (hack-local-variables . tlaplus-dev-mode-maybe)))
```

From a checkout:

```elisp
(use-package tlaplus
  :load-path "~/src/tlaplus-el"
  :commands (tlaplus-mode tlaplus-cfg-mode tlaplus-dev-mode)
  :mode ("\\.tla\\'" . tlaplus-mode))
```

### The TLA+ tools

Any of these works; they are tried in this order:

1. `tlaplus-tools-jar`: path to `tla2tools.jar`, run with `tlaplus-java-program`.
2. Programs on `exec-path`, named as in `tlaplus-tool-programs` (the defaults
   match nixpkgs' `tlaplus18`: `tlc`, `tlasany`, `pcal`, `tlatex`, `tlarepl`).
   For example, `nix profile install nixpkgs#tlaplus18`.
3. If neither is available and `nix` is, `nix shell nixpkgs#tlaplus18 --command …`
   (`tlaplus-use-nix`, `tlaplus-nix-installable`). A project can pin its own
   toolchain by setting `tlaplus-nix-installable` to e.g. `".#tlaplus"` in
   `.dir-locals.el`. This repository's flake exports one as
   `github:jahkeup/tlaplus-el#tlaplus`.

Options that choose which programs run (`tlaplus-tools-jar`,
`tlaplus-nix-installable`, `tlaplus-use-nix t`) or what arguments they get
are never treated as safe local values, so Emacs asks before a project's
`.dir-locals.el` can set them.

Extra module directories, such as the CommunityModules, go in
`tlaplus-library-path`.

### Alternative implementations of the tools

The package talks to the tools through backends (`tlaplus-backend.el`).
A *checker* runs models and a *parser* checks syntax for Flymake and
`tlaplus-sany-check`. Everything else (the modes, model discovery and
wiring, the run buffer, results, ERT) is the same whichever is used. The
defaults are TLC and SANY from TLA+ 1.8. Also provided:

| Name | Kind | Notes |
|---|---|---|
| `tla-rs` | checker and parser | [tla-rs](https://github.com/bbcvc/tla-rs), a Rust implementation of TLC's command line, messages and exit codes. Module directories are passed with `-library` (`-I` for parsing). No JVM. |

Choose with `tlaplus-checker` / `tlaplus-parser` (globally or in
`.dir-locals.el`), per model with `:checker` in `tlaplus-models`, or per run
with `C-u` before `tlaplus-test-dwim`, `tlaplus-run-suite`,
`tlaplus-run-model` or `tlaplus-check-assertion`. The program is looked up
in `tlaplus-tool-programs` like the Java tools. `nix shell` is only used for
it if `tlaplus-nix-tool-installables` names a source, e.g.
`'((tla-rs . "github:jahkeup/tlaplus-el#tla-rs"))`.

Another implementation that follows TLC's interface needs only a definition:

```elisp
(add-to-list 'tlaplus-tool-programs '(my-tlc "my-tlc" nil))
(defvar my-tlc-arguments '("-workers" "auto"))
(tlaplus-define-checker 'my-tlc
  :tool 'my-tlc
  :arguments 'my-tlc-arguments
  :library (tlaplus-library-flag "-lib") ; or the default JVM property
  :metadir nil)                          ; whether it takes -metadir
```

Implementations that differ can supply their own `:classify` (output and
exit status to a result) and `:error-regexps` (locations for `next-error`).
Parsers are defined the same way with `tlaplus-define-parser`, and must
report errors in SANY's format, on stdout or (`:stream 'stderr`) stderr.

`make conformance` holds every registered implementation to TLA+ 1.8's
behaviour on the same `.tla` and `.cfg` inputs. That means the same verdict
class, exit status, message and state counts for passing, invariant,
deadlock, liveness, `Assert`, parse-error, config-error and library-module
cases, navigable error traces, and SANY's diagnostics. Missing
implementations are skipped; list them in `TLAPLUS_CONFORMANCE_REQUIRE` to
fail instead. The flake check `conformance-tla-rs` builds tla-rs from source
and requires it, and `NIX_SHELL=tla-rs scripts/nix-run make conformance`
runs the same locally.

tla-rs 0.3.0 matches TLC 1.8 on every case except two, which are recorded as
known divergences (expected failures, so a fix upstream shows up as an
unexpected pass):

* An undefined invariant in the configuration exits 75 instead of 151. The
  package still reports it as an error with TLC's message.
* An unclosed parenthesis is reported as `syntax error at line 1, column 1`
  instead of SANY's `Encountered "====" at line 6, column 1`, so Flymake
  marks the first line.

Liveness violations name the property (`Temporal property P was violated.`),
as later TLC builds do; the suite accepts either wording.

### Tree-sitter

```elisp
(add-to-list 'major-mode-remap-alist '(tlaplus-mode . tlaplus-ts-mode))
```

Install the grammar with `M-x treesit-install-language-grammar RET tlaplus`,
or with Nix: `(epkgs.treesit-grammars.with-grammars (g: [ g.tree-sitter-tlaplus ]))`.

## Usage

### Keys

In `tlaplus-mode` (`C-c C-t` also holds every command, see below):

| Key | Command |
|---|---|
| `C-c C-c` | `tlaplus-test-dwim`: check the models of this spec |
| `C-c C-a` | `tlaplus-check-assertion`: check a single invariant or property |
| `C-c C-s` | `tlaplus-sany-check`: parse with SANY in a compilation buffer |
| `C-c C-p` | `tlaplus-pcal-translate` |
| `C-c C-o` | `ff-find-other-file`: toggle between `Spec.tla` and `Spec.cfg` |
| `C-c C-z` | `tlaplus-repl` |

`tlaplus-command-map` (on `C-c C-t` in TLA+ buffers and on
`tlaplus-dev-mode-prefix`, `C-c +` by default, in `tlaplus-dev-mode`):

| Key | Command |
|---|---|
| `t` | `tlaplus-test-dwim` |
| `m` | `tlaplus-run-model` |
| `s` | `tlaplus-run-suite` |
| `a` | `tlaplus-check-assertion` |
| `r` | `tlaplus-rerun` |
| `c` | `tlaplus-sany-check` |
| `p` | `tlaplus-pcal-translate` |
| `i` | `tlaplus-repl` |

### What `tlaplus-test-dwim` runs

1. Models wired to the buffer through `tlaplus-associated-models` or
   `tlaplus-model:` annotations.
2. In a `.cfg` buffer, that model.
3. In a `.tla` buffer, the models whose spec is this file, or, if there are
   none, models of specs that `EXTENDS`/`INSTANCE` it.
4. Otherwise, the whole project suite.

### The suite

By default the suite is every TLC model in the project, found with
`project-files` (so ignored files are skipped). A `.cfg` belongs to the
`.tla` of the same name, or to the spec named in a `\* tlaplus-spec: Spec.tla`
comment. To list the models explicitly, set `tlaplus-models` in
`.dir-locals.el`:

```elisp
((nil . ((tlaplus-models
          . ("specs/MC.cfg"
             (:name "liveness" :spec "specs/MC.tla" :config "specs/Live.cfg"
              :args ("-workers" "4"))))
         (tlaplus-library-path . ("specs/modules")))))
```

An entry may also be `(:name "impl" :command "go test ./..." :directory ".")`,
which runs any shell command as part of the suite and judges it by exit
status. This is handy for trace validation, where the implementation's tests
produce traces that TLC then checks. Only entries made of `:name`, `:spec`
and `:config` (or plain paths) are safe local values. Emacs asks before
accepting `:command` or `:args`.

### Wiring implementation code to its spec

Annotate the implementation in any comment syntax:

```go
// tlaplus-model: specs/Raft.cfg
// tlaplus-model: specs/Raft.cfg#LeaderCompleteness
func (r *Raft) becomeLeader() { … }
```

`path#Name` checks only that invariant or property: the model's
configuration is copied with every other `INVARIANT`/`PROPERTY` removed.
Paths are relative to the file, or to the project root. Alternatively, set
`tlaplus-associated-models` per directory:

```elisp
((go-mode . ((tlaplus-associated-models . ("specs/Raft.cfg")))))
```

With `(add-hook 'hack-local-variables-hook #'tlaplus-dev-mode-maybe)`,
`tlaplus-dev-mode` turns on by itself in wired-up buffers. Then `C-c + t`
from the implementation runs its models, and `C-c + s` runs everything.

Hook into results with `tlaplus-run-finished-functions`, which is called
with a list of `tlaplus-result` structs (`tlaplus-result-status` is `pass`,
`fail` or `error`).

### ERT

```elisp
(require 'tlaplus-ert)

(tlaplus-ert-deftest raft-is-safe
  :spec "specs/Raft.tla" :config "specs/Raft.cfg")

(tlaplus-ert-deftest broken-model-is-caught
  :config "specs/Broken.cfg" :expect fail
  :message "Invariant .* is violated")
```

`M-x tlaplus-ert-run-suite` runs every model of the project as an ERT test.

### Useful options

* `tlaplus-tlc-arguments`: default `("-workers" "auto" "-noGenerateSpecTE")`.
* `tlaplus-tlc-metadir`: `temp` (default) keeps `states/` out of your tree.
* `tlaplus-indent-offset`: default 4.
* `tlaplus-prettify-symbols-alist`: the Unicode rendering.
* `tlaplus-pcal-arguments`, `tlaplus-pcal-write-cfg`, `tlaplus-pcal-keep-old`.

## Development

Everything needed (Emacs 31 and 30, package-lint, the tree-sitter grammar and
the TLA+ 1.8 tools) comes from the Nix flake:

```sh
scripts/nix-run                       # make check (compile, lint, test) on Emacs 31
scripts/nix-run make test             # any command inside the dev shell
NIX_SHELL=emacs30 scripts/nix-run     # the same on Emacs 30
nix run .#test                        # or as flake apps: test, test-emacs30, lint, check
nix flake check                       # every check, sandboxed, plus a MELPA-style build
make conformance                      # only the TLA+ 1.8 conformance suite
```

Without Nix, `make check` works with any Emacs 30+ on `PATH`. Tests that
need the TLA+ tools or the grammar are skipped when those are missing.
`make lint` needs package-lint.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
