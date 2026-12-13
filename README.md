# tlaplus.el

Emacs support for writing [TLA+](https://lamport.azurewebsites.net/tla/tla.html)
specifications next to the code that implements them: editing TLA+ and
PlusCal, checking with SANY as you type, and running TLC models as a test
suite from spec, model *and* implementation buffers.

It builds on Emacs' own facilities (`prog-mode`, `syntax-propertize`,
`compilation-mode`, Flymake, `project.el`, xref, eldoc, imenu,
`completion-at-point`, `prettify-symbols-mode`, tree-sitter, ERT) instead of
replacing them. Requires Emacs 30.1 or newer.

The manual is in Emacs: `M-x tlaplus-info`, `C-c C-t h` in a TLA+ buffer,
or `C-h i m tlaplus`. It covers every feature, and links to the TLA+
resources and tool documentation this package follows.

## Try it

```sh
nix run github:jahkeup/tlaplus-el#try          # or, from a checkout: nix run .#try
nix run .#try -- -nw                           # in the terminal
nix run .#try -- path/to/Spec.tla              # your own files instead of the tour
```

This starts a disposable Emacs with the package and everything it can use:
TLC/SANY/PlusCal (TLA+ 1.8), Apalache, TLATeX with TeX Live, AUCTeX and the
tree-sitter grammar. Flymake (SANY and Apalache types), tree-sitter
highlighting, `tlaplus-dev-mode` and Org Babel are enabled, on top of
[better-defaults](https://git.sr.ht/~technomancy/better-defaults) for a
quiet, conventional interface. Your own Emacs configuration is neither read
nor touched.

It opens a writable copy of [examples/](examples), a guided tour
(`README.org`) with specs, models, a PlusCal algorithm, implementation code
wired to its model, and live Babel blocks.

Nothing is left on disk. The session's configuration, history, caches,
`TMPDIR` (so TLC's and Apalache's run directories), the tools' XDG and TeX
caches, and the tour's copy all live in one directory that is removed on
exit. Backups, auto-saves and lock files are off, so files you open get
none beside them. `TLAPLUS_TRY_KEEP=1` keeps the directory for inspection.
`nix profile install .#try` installs the same thing as `tlaplus-emacs`.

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
| Org | `tlaplus`/`tla` and `tlaplus-cfg` blocks: editing, Babel evaluation (check, parse, translate, typeset) with `:cache`, and TLATeX output for LaTeX and HTML export. |
| TLATeX | Typeset a spec as PDF, TLA+ fragments as LaTeX or SVG/PDF images, and `tla` environments of LaTeX documents, with AUCTeX support. |
| ERT | `tlaplus-ert-deftest` and `tlaplus-ert-run-suite` run model checks as ERT tests. |
| Apalache | Bounded symbolic checking of any model, inductive-invariant proofs, and type checking (Flymake, annotations, eldoc). |
| Doctor | `tlaplus-doctor` probes every installed tool with small specs and reports whether it works with this package, with remedies. |
| Tools | The TLA+ tools are found as installed programs (`tlc`, `tlasany`, `pcal`, … as packaged by nixpkgs' `tlaplus18`), from an explicit `tla2tools.jar`, from the project's environment (direnv with envrc or buffer-env), or, if you enable it, through Nix. |

## Installation

Install from the Git repository with your package manager. Emacs 30.1 or
newer is required. The recipe, in MELPA's format
([recipes/tlaplus](recipes/tlaplus)):

```elisp
(tlaplus :fetcher github :repo "jahkeup/tlaplus-el")
```

For example:

```elisp
;; straight.el
(use-package tlaplus
  :straight (tlaplus :type git :host github :repo "jahkeup/tlaplus-el"))

;; Elpaca
(use-package tlaplus
  :ensure (tlaplus :host github :repo "jahkeup/tlaplus-el"))

;; quelpa
(quelpa '(tlaplus :fetcher github :repo "jahkeup/tlaplus-el"))

;; Emacs 30's built-in package-vc
(use-package tlaplus
  :vc (:url "https://github.com/jahkeup/tlaplus-el.git"))
```

Then enable checking as you type, and the implementation-code commands in
wired-up buffers:

```elisp
(add-hook 'tlaplus-mode-hook #'tlaplus-flymake-setup)
(add-hook 'tlaplus-mode-hook #'tlaplus-apalache-flymake-setup) ; with Apalache
(add-hook 'hack-local-variables-hook #'tlaplus-dev-mode-maybe)
(add-hook 'LaTeX-mode-hook #'tlaplus-auctex-setup) ; TLA+ in AUCTeX documents
```

### The TLA+ tools

Any of these works; they are tried in this order:

1. `tlaplus-tools-jar`: path to `tla2tools.jar`, run with `tlaplus-java-program`.
2. Programs on `exec-path`, named as in `tlaplus-tool-programs` (the defaults
   match nixpkgs' `tlaplus18`: `tlc`, `tlasany`, `pcal`, `tlatex`, `tlarepl`).
   For example, `nix profile install nixpkgs#tlaplus18`.
3. Through Nix, only if you enable it with `tlaplus-use-nix` (`auto`: when
   nothing else is found; `t`: always). It runs
   `nix shell nixpkgs#tlaplus18 --command …`, fetching the tools on first use.

#### Per-project tools: direnv and Nix flakes

A project that pins its tools, for example in a flake's dev shell, works
best with [direnv](https://direnv.net/) (`use flake` in `.envrc`) and
[envrc](https://github.com/purcell/envrc) or
[buffer-env](https://elpa.gnu.org/packages/buffer-env.html). They give
each buffer the project's `PATH`, so the tools are simply "installed
programs" (step 2), and runs, Flymake, Babel and the REPL all use them.

Without direnv, Nix can run the tools from the project's flake:

```elisp
;; Your init file: allow Nix, but only when a tool is not installed.
(setq tlaplus-use-nix 'auto)

;; A package of the project's flake...
(setq tlaplus-nix-installable ".#tlaplus")
;; ...or its default dev shell.
(setq tlaplus-nix-subcommand 'develop
      tlaplus-nix-installable ".")
```

Relative flakes are looked up from the spec's directory upwards. This
repository's flake exports the 1.8 tools as
`github:jahkeup/tlaplus-el#tlaplus`.

Options that choose which programs run (`tlaplus-tools-jar`,
`tlaplus-nix-installable`, `tlaplus-nix-subcommand`, `tlaplus-use-nix` other
than nil) or what arguments they get are never treated as safe local
values, so Emacs asks before a project's `.dir-locals.el` can set them.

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
| `everystate` | checker and PlusCal translator | [everystate](https://github.com/mattzcarey/everystate) 0.4.9 (Rust, no JVM), TLC's command line and exit codes; matches TLC 1.8 on every conformance case. Its translator follows `pcal.trans` 1.12, which lists `pc` first; the translations check alike. Experimental. |
| `tla-rs` | checker and parser | [tla-rs](https://github.com/bbcvc/tla-rs) 0.3.0 (Rust, no JVM), TLC's command line and exit codes, SANY-style reports. Two recorded divergences. Experimental. |

Both are young, single-maintainer projects. The flake pins one release of
each, and a bump goes through the conformance suite before it lands. The
defaults stay the Java tools.

PlusCal translation goes through `tlaplus-pcal-translator` (`pcal`, the
Java translator, by default; or `everystate`).

Choose with `tlaplus-checker` / `tlaplus-parser` / `tlaplus-pcal-translator` (globally or in
`.dir-locals.el`), per model with `:checker` in `tlaplus-models`, or per run
with `C-u` before `tlaplus-test-dwim`, `tlaplus-run-suite`,
`tlaplus-run-model` or `tlaplus-check-assertion`. The program is looked up
in `tlaplus-tool-programs` like the Java tools. With `tlaplus-use-nix`, it
comes from a dev shell (`tlaplus-nix-subcommand` `develop`) or from the
source `tlaplus-nix-tool-installables` names, e.g.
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
fail instead. The flake checks `conformance-tla-rs` and
`conformance-everystate` build each from source and require it, and
`NIX_SHELL=tla-rs scripts/nix-run make conformance` (or
`NIX_SHELL=everystate`) runs the same locally. PlusCal translators must
translate the conformance algorithms exactly as TLA+ 1.8 does, check alike
under TLC, and report errors the same way.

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

### Apalache

[Apalache](https://apalache-mc.org) checks TLA+ symbolically with an SMT
solver instead of enumerating states, and type checks specs annotated with
`\* @type: ...;` comments. Install `apalache-mc`, or use this flake, which
packages the release with JDK 25. Then:

* **Type checking as you edit.**
  `(add-hook 'tlaplus-mode-hook #'tlaplus-apalache-flymake-setup)` adds
  Apalache's type errors to Flymake next to SANY's. It only runs in buffers
  with annotations. `C-c C-t y` (`tlaplus-apalache-typecheck`) runs it in a
  compilation buffer.
* **Annotations** are highlighted in every TLA+ buffer, and eldoc shows a
  definition's declared type.
* **Bounded checking.** `C-u C-c C-c` and pick `apalache` (or set
  `:checker apalache` on a model, or `tlaplus-checker`). Any model works:
  Apalache reads TLC configurations. Runs explore up to
  `tlaplus-apalache-length` steps, which a model's `:args ("--length=20")`
  or Babel's `:length` overrides. A pass reads "no error up to length N
  (bounded)". Counterexamples are shown in the run buffer.
  `apalache-simulate` runs random symbolic runs instead.
* **Inductive invariants.** `C-c C-t v` (`tlaplus-check-inductive`) proves
  that an invariant holds initially, is preserved by every step from any
  state satisfying it, and optionally implies a safety property. This holds
  for every reachable state, however large the state space, which model
  checking can't give you. The invariant is used as an initial predicate,
  so it must constrain every variable (conjoin `TypeOK`). In Org:
  `:action inductive :invariant IndInv :safety Safe`.

Apalache only finds modules beside the spec, so `tlaplus-library-path`
modules are staged next to it for each run.

### Tree-sitter

```elisp
(add-to-list 'major-mode-remap-alist '(tlaplus-mode . tlaplus-ts-mode))
```

Install the grammar with `M-x treesit-install-language-grammar RET tlaplus`,
or with Nix: `(epkgs.treesit-grammars.with-grammars (g: [ g.tree-sitter-tlaplus ]))`.

## Usage

### Checking the installation

`M-x tlaplus-doctor` (`C-c C-t d`) checks the tools as this package will use
them, from the current buffer's directory so project settings apply. It
does more than look for programs. Each checker, parser and PlusCal
translator runs on small probe specs, and the report confirms that:

- holding models pass, with TLC's state counts;
- violations are detected and named;
- counterexamples point into the spec;
- modules on `tlaplus-library-path` are found;
- parse and translation errors are located.

TLATeX (style, typesetting, PDF, SVG) and Apalache's type checking are
probed too. The selected checker, parser and translator must work. Other
installed implementations are probed so `C-u` choices work, and missing
ones are listed with what to install. For scripts and CI:

```sh
emacs --batch -l tlaplus -f tlaplus-doctor-batch   # exits 1 on failures
make doctor                                        # the same, from a checkout
```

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
| `C-c C-e` | `tlaplus-tex-buffer`: typeset as PDF with TLATeX |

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
| `e` | `tlaplus-tex-buffer` |
| `v` | `tlaplus-check-inductive` (Apalache) |
| `y` | `tlaplus-apalache-typecheck` |
| `d` | `tlaplus-doctor`: check the installation |
| `h` | `tlaplus-info`: the manual |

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

### Org

`tlaplus` (or `tla`) and `tlaplus-cfg` source blocks edit with
`tlaplus-mode` and `tlaplus-cfg-mode` (`C-c '`), are highlighted in place,
and tangle with `:tangle`. Babel evaluation (`ob-tlaplus`) is autoloaded;
the `:action` header argument chooses what `C-c C-c` does:

| `:action` | Result |
|---|---|
| `check` (default) | Model checks the block with the model given by `:cfg` (a named `tlaplus-cfg` block or a `.cfg` file; default `MODULE.cfg` beside the Org file). `:invariant NAME` checks only that invariant or property, `:checker` and `:args` as for models, `:length N` bounds bounded checkers (Apalache), `:var Max=10` sets a model constant (strings are TLA+ expressions), `:report` is `summary`, `table`, `trace` (the counterexample) or `output`. |
| `inductive` | With Apalache, checks that `:invariant` is inductive and, with `:safety`, implies that property. |
| `parse` | The parser's (SANY's) errors, at the block's own line numbers. |
| `translate` | The module with its PlusCal algorithm translated (use `:wrap src tlaplus`). |
| `typeset` | TLATeX's LaTeX (with `:results latex`), or an image with `:results file :file spec.svg` (or `.pdf`). `:kind pcal` / `ppcal` typesets a PlusCal algorithm. |

`:var` makes a block a knob. Change the value and re-evaluate, and only
then does the cached result re-run, because `:var` is part of the cache
key. A block may hold a fragment instead of a module; it is wrapped in a module
named by `:module` (default `Spec`) that extends `:extends`. Modules beside
the Org file can be extended. `:noweb` composes blocks, and a
`tlaplus-cfg` block with `:spec NAME` checks that spec.

```org
#+name: model
#+begin_src tlaplus-cfg
CONSTANT Max = 3
SPECIFICATION Spec
INVARIANTS TypeOK Small
#+end_src

#+name: counter
#+begin_src tlaplus :cfg model :cache yes :exports both
---- MODULE Counter ----
...
====
#+end_src

#+RESULTS[d5ad7c…]: counter
: FAIL Counter: Invariant Small is violated.
```

Results are ordinary Babel results. With `:cache yes` a report is kept, and
reused by export, until the block or its header arguments change, so
publishing does not re-run TLC. For export, typeset blocks give LaTeX for
`ox-latex` (TLATeX's style is inlined into the exported `.tex`, so it
builds without `tlatex.sty`) and SVG images for `ox-html`. LaTeX cannot
include SVG, so use `.pdf` images or LaTeX results for LaTeX exports.

### TLATeX and AUCTeX

TLATeX needs a TeX installation (`latex`, `pdflatex`; images also use
`dvisvgm` and the `standalone` class).

* `C-c C-e` (`tlaplus-tex-buffer`) typesets the current spec as a PDF, with
  `tlaplus-tex-module-arguments` (default `-shade`), in a temporary
  directory so no TLATeX files land beside the spec.
* `tlaplus-tex-typeset` and `tlaplus-tex-render` typeset TLA+ or PlusCal
  as LaTeX, or as an SVG/PDF image, for use from Lisp.
* LaTeX documents that `\usepackage{tlatex}` and write TLA+ in `tla`,
  `pcal` or `ppcal` environments get AUCTeX support with
  `(add-hook 'LaTeX-mode-hook #'tlaplus-auctex-setup)`: the environments
  are known and treated as verbatim, and `C-c C-c TLATeX`
  typesets them in place (TLATeX adds a `tlatex` environment after each;
  running it again updates them) and puts `tlatex.sty` beside the
  document if it has none, so the next LaTeX run builds. Without AUCTeX,
  `M-x tlaplus-tex-process-file` does the same.

`tlatex.sty` ships inside `tla2tools.jar`. The package regenerates an
identical copy from TLATeX's own output into `tlaplus-tex-cache-directory`,
which works however the tools are installed, or uses
`tlaplus-tex-style-file`. TLATeX's LaTeX mode (`tla2tex.TeX`) has no wrapper
in nixpkgs; it runs with `tlaplus-tools-jar` or with the Java and jar of an
installed `tlc`/`tlatex` wrapper.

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

See [CONTRIBUTING.md](CONTRIBUTING.md) for the workflow and how to add a
checker or parser, and [AGENTS.md](AGENTS.md) for the design and the details
that are easy to get wrong.

Everything needed (Emacs 31 and 30, package-lint, AUCTeX, the tree-sitter
grammar, the TLA+ 1.8 tools and TeX Live for TLATeX) comes from the Nix
flake:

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
