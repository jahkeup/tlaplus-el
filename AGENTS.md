# AGENTS.md

Guidance for agents (and people) changing tlaplus.el. Read it before the
code: most of what is below was learned by breaking something. Human
contribution workflow, style and the backend how-to are in
[CONTRIBUTING.md](CONTRIBUTING.md); user-facing behaviour is in
[README.md](README.md).

## Intent

- **Write TLA+ next to the code it specifies, and check it like tests.**
  Specs, TLC models and implementation buffers share one set of commands
  (`tlaplus-test-dwim` and friends). Implementation code is wired to
  models with `tlaplus-model:` comments or `tlaplus-associated-models`.
  Without wiring, the whole project suite runs.
- **Extend Emacs; don't replace it.** Use `prog-mode`, `syntax-propertize`,
  `compilation-mode`, Flymake, `project.el`, xref, eldoc, imenu, capf,
  `ff-find-other-file`, `prettify-symbols-mode`, treesit, ERT, Org Babel and
  AUCTeX's own extension points. New UI should be an existing mechanism
  configured for TLA+.
- **No dependencies beyond Emacs 30.1.** Org, AUCTeX and ERT are used only
  from autoloaded, optional files (`ob-tlaplus.el`, `tlaplus-auctex.el`,
  `tlaplus-ert.el`), and `(require 'tlaplus)` does not load them.
- **TLA+ 1.8 is the contract.** The behaviour of the Java tools in nixpkgs'
  `tlaplus18` (TLC 2.18 and SANY) is the reference for every
  implementation: verdicts, exit codes, messages and error formats. The
  conformance suite enforces it.
- **Reproducible with Nix.** The flake supplies everything needed to test:
  both Emacs versions, package-lint, AUCTeX, the tree-sitter grammar,
  `tlaplus18`, TeX Live, and the pinned alternatives `tla-rs` and
  `everystate`.

## Architecture

Files are layered; each file depends only on those listed above it.

| File | Role |
|---|---|
| `tlaplus-core.el` | Customization group; `tlaplus-tool-command` resolves a tool (see the resolution order below); `tlaplus-project-root`; module directories (`tlaplus-library-path`) and the JVM property environment. |
| `tlaplus-backend.el` | The seam to concrete tools. **Checkers** (`tlaplus-define-checker`: tool, default-argument variable, how module directories are passed, `-metadir` support, classifier, error regexps) and **parsers** (`tlaplus-define-parser`: tool, argument function, library function, stdout or stderr). Also TLC's output format: exit-code table, `tlaplus-tlc-classify`, compilation regexps, `tlaplus-merge-arguments`. Also PlusCal **translators** (`tlaplus-define-translator`). Defines `tlc`/`sany`/`pcal` (defaults), `tla-rs` (checker, parser) and `everystate` (checker, translator). |
| `tlaplus-mode.el` | Major mode: syntax, PlusCal-as-code, font-lock, indentation, imenu/xref/eldoc/capf, keymaps (`tlaplus-command-map` is shared). |
| `tlaplus-cfg-mode.el` | TLC `.cfg` mode, selected via `magic-mode-alist`. Section parser used to derive single-assertion models (`tlaplus-cfg-with-assertion`). `tlaplus-cfg-spec-file` (same name, or a `\* tlaplus-spec:` comment). |
| `tlaplus-tlc.el` | `tlaplus-model` and `tlaplus-result` structs, invocations, sync (`tlaplus-tlc-run-sync`) and queued async (`tlaplus-tlc-run`) runs in `tlaplus-tlc-mode` (a compilation mode), summaries, rerun, `tlaplus-sany-check`, REPL. |
| `tlaplus-flymake.el` | Flymake backend through the selected parser; SANY output parser `tlaplus-flymake-parse` (reused by Babel). |
| `tlaplus-pcal.el` | PlusCal translation in place. |
| `tlaplus-project.el` | Suite discovery (`project-files`), entries (`tlaplus-models`), wiring (`tlaplus-associated-models`, annotations, `path#Assertion`), `tlaplus-models-for-buffer` (the DWIM order), commands, `tlaplus-dev-mode`, local-value safety predicates. |
| `tlaplus-ert.el` | `tlaplus-ert-deftest`, suite-as-ERT. |
| `tlaplus-ts-mode.el` | Tree-sitter variant derived from `tlaplus-mode`, for font-lock, imenu and defuns only. |
| `tlaplus-tex.el` | TLATeX: style regeneration, `tlaplus-tex-typeset`/`-render`/`-process-file`/`-buffer`. |
| `ob-tlaplus.el` | Org Babel: actions check/parse/translate/typeset, header arguments, LaTeX export filter. |
| `tlaplus-auctex.el` | AUCTeX style hook and "TLATeX" command. |
| `tlaplus-apalache.el` | Apalache: invocation (subcommands, staging), classifier, counterexample report, Snowcat Flymake backend, `tlaplus-apalache-typecheck`, inductive invariants. Its checkers and settings are registered in `tlaplus-backend.el` (functions autoloaded), so naming `apalache` in .dir-locals works before the file loads. |
| `tlaplus-doctor.el` | `tlaplus-doctor` / `tlaplus-doctor-batch`: runs every registered checker, parser and translator (and TLATeX, Apalache types) on embedded probe specs through the real code paths and reports ok/warn/fail/skip. The user-facing form of the conformance contract. |
| `doc/tlaplus.texi` | The Info manual (`M-x tlaplus-info`): user-facing reference, kept brief on TLA+ itself and linking to verified upstream documentation. MELPA builds it. `make info` builds it locally, with warnings as errors. |
| `tlaplus.el` | Package headers (MELPA reads these) and eager requires of the core files. |

Data flow for a check: a buffer gives a list of `tlaplus-model`s
(`tlaplus-models-for-buffer`). Each model is turned into an invocation
(command plus environment) by its checker, run by `tlaplus-tlc-run`, and
classified into a `tlaplus-result` by the checker's classifier. The result
is then reported in the run buffer, to `tlaplus-run-finished-functions`, to
ERT, or as a Babel result.

## Invariants: do not break these

- **Tool resolution order** (`tlaplus-tool-command`):
  1. With a Java class: `tlaplus-tools-jar`.
  2. With a program name: that program on `exec-path`.
  3. With a class but no program: the Java and jar parsed from an
     installed tla2tools wrapper script (`tlaplus-wrapper-java-command`).
  4. Only when `tlaplus-use-nix` is non-nil (it is nil by default):
     `nix shell` on `tlaplus-nix-installable` (Java tools) or on
     `tlaplus-nix-tool-installables` (others), or `nix develop` on
     `tlaplus-nix-installable` for every tool without its own entry
     when `tlaplus-nix-subcommand` is `develop`.

  A tool with a nil class never uses the jar or the `tlaplus18` installable.
- **Classification.** Exit 0 means pass, unless an `Error:` line is present.
  Exits 10 to 14 are fail (10 assumption, 11 deadlock, 12 safety,
  13 liveness, 14 `Assert`). Everything else is error. Some older TLC
  releases exit 0 on violations, so known violation messages still mean
  fail. The message is the first `Error:` paragraph, joined into one line.
- **Safety of file-local values.** Anything that chooses which program runs
  (`tlaplus-tools-jar`, `tlaplus-nix-installable`, `tlaplus-nix-subcommand`,
  any non-nil `tlaplus-use-nix`), or
  what arguments it gets (TLC/pcal arguments, `:args`, `:command`, string
  metadirs), must not be `:safe`. Registered checker and parser names are
  safe, because they only select programs the user configured. Model
  entries are safe only if they consist of `:name`/`:spec`/`:config`/a
  registered `:checker`. Test new options against `safe-local-variable-p`.
- **Nothing is written beside the user's files** except what they asked for:
  translated specs, Babel `:file` results, and the copied `tlatex.sty` for
  AUCTeX (only if absent). TLC metadirs, TLATeX scratch files, pcal's `.old`
  and Flymake copies all go to temporary directories, which are removed
  afterwards, including on error, on kill, and when a run is replaced.
- **Remote (TRAMP) files.** Temporary files are created with
  `make-nearby-temp-file`, processes use `:file-handler t`, and paths passed
  to tools go through `file-local-name`.
- **Keymaps.** Major-mode bindings use `C-c C-<letter>`. The minor mode uses
  `tlaplus-dev-mode-prefix` (`C-c +`). Never bind `C-c <letter>`.

## Critical details

### Emacs Lisp traps hit in this code base

- **`syntax-ppss` with a position moves point and may run
  `syntax-propertize`, which clobbers match data.** Inside search loops this
  caused infinite loops and wrong matches. Always use `tlaplus--ppss`, which
  preserves both, and read `match-string` before calling anything that
  might search.
- **`split-string` (and most string functions) clobber match data.** Read
  every group first.
- **Bind `case-fold-search` to nil** in every keyword search. Otherwise `IN`
  matches the `in` of `\in` and of comments. The entry points
  (`tlaplus-calculate-indentation`, `tlaplus-definitions`,
  `tlaplus-syntax-propertize`, ...) bind it.
- **rx `space` and `\s-` depend on the current syntax table.** In TLA+
  buffers newline has comment-end syntax, so they don't match it. Use
  explicit sets like `(in " \t\n")`.
- **Write rx character sets as `(in ...)`, not `(any ...)`.** package-lint
  mistakes `(any ...)` for the Emacs 31 function `any` and demands
  `(emacs "31.1")`.
- **`process-file` and `call-process` run in the current buffer's
  `default-directory`.** A reused hidden output buffer keeps the directory of
  whoever created it. Set `default-directory` *inside*
  `with-current-buffer`.
- **`process-environment`, `exec-path` and the options can be
  buffer-local** (envrc, buffer-env, `.dir-locals.el`). A `let` of a
  buffer-local variable binds only that buffer's value, so it is lost
  after `with-current-buffer`. Start processes in other buffers with
  `tlaplus--with-environment` or `tlaplus--with-temp-buffer`. A buffer
  that builds commands later (the run buffer, the REPL) gets
  `tlaplus--local-settings` applied. `compilation-start` reads
  `compilation-environment` from the caller, so bind that instead.
- **Code inside `with-temp-buffer` runs in that buffer.** Look up Org named
  blocks, buffer-local settings and so on before entering it (an Org Babel
  `:cfg` bug).
- **Faces without variables** (`font-lock-number-face`,
  `font-lock-operator-face`, `font-lock-variable-use-face`, ...) must be
  quoted in font-lock keywords.
- **`defcustom` in files without a `defgroup` needs `:group 'tlaplus`.**
- **Stale `.elc` files shadow sources.** The Makefile sets
  `load-prefer-newer`. Run `make clean` before ad-hoc `emacs -batch -L .`
  runs.

### TLA+ syntax in Emacs

- Block comments `(* *)` nest through the syntax table (`(` `1n`, `*` `23n`,
  `)` `4n`). `\*` line comments are style b, marked by `syntax-propertize`
  because the syntax table can't express two comment starters sharing `*`.
  `\` has escape syntax, which is harmless for `\in` and similar.
- PlusCal algorithms live inside `(* --algorithm ... *)` (P- or C-syntax).
  The opening and closing delimiters get punctuation syntax, so the body is
  code. An edit lines away can create or remove an algorithm, so
  `tlaplus--syntax-propertize-extend-region` moves the start back to a
  block's opener or to a stale neutralised `(*`. Typing incrementally
  differs from inserting at once; test both.
- Text after the last `====` is a comment (a generic comment fence).
- Indentation is heuristic and tested for fixed points: re-indenting the
  fixtures must change nothing. Junction lists align on the nearest same
  bullet. `THEN`/`ELSE` align with `IF`, `IN` with `LET`, `[]` with
  CASE + 2. Searches stop at the enclosing top-level definition.
- Prettify-symbols composes `/\` (2 characters) into 1 glyph, so it
  visually misaligns junction lists. It is off by default.

### The TLA+ tools

- **nixpkgs `tlaplus18` programs:** `tlc`, `tlasany`, `pcal`, `tlatex`,
  `tlarepl`. Each is a bash script whose last line is
  `exec "<java>" <opts> -cp <jar> <class> "$@"`; `tlaplus--wrapper-re`
  depends on that shape. There is no wrapper for `tla2tex.TeX`.
- **TLC** leaves `states/` and `*_TTrace_*` files beside the spec unless
  given `-metadir` (a temporary directory) and `-noGenerateSpecTE`. An
  absolute `-config` path works. TLC lets a repeated option's last
  occurrence win; other implementations reject repeats, so model
  arguments replace defaults through `tlaplus-merge-arguments`.
- **SANY exits 0 on semantic errors.** Diagnostics come from parsing the
  output (`tlaplus-flymake-parse`). It also reports the same error more than
  once (deduplicated), and reports errors of imported modules against those
  modules.
- **The module path** reaches the Java tools only as the JVM property
  `-DTLA-Library`. The wrappers don't forward JVM options, so it goes
  through `JAVA_TOOL_OPTIONS`; the resulting "Picked up ..." line on stderr
  is harmless. Other implementations take flags (`tla-rs -library`, `-I` for
  its exporter; `everystate`/`manyan` `-DTLA-Library=` as an argument).
- **Flymake** checks a temporary copy named `<Module>.tla` (SANY requires
  the file name to match the module) with the original directory on the
  module path. The command is built in the buffer's own directory *before*
  switching to the temporary one. A separate stderr pipe can still hold
  output when the sentinel runs, so it is drained.
- **pcal** writes a `.cfg` (always pass `-nocfg` unless asked) and a `.old`
  backup (deleted).
- **Compilation buffers:** each model's output starts with
  `tlaplus: Entering directory '<dir>'`, so `next-error` resolves
  `Module.tla` per model. The location regexp uses `(N "%s.tla")` for the
  module name. Trace states (`State N: <...>`) are warning-level, because
  info-level is below `compilation-skip-threshold` and `next-error` would
  skip them.

### TLATeX

- `tla2tex.TLA` (`tlatex`) typesets a whole module as a document.
  `tla2tex.TeX` replaces or adds a `tlatex` environment after each
  `tla`/`pcal`/`ppcal` environment of a LaTeX file, so re-running it is
  idempotent. It has no `-shade` option. It writes `<file>.old` and
  `tlatex.*` scratch files into its working directory, so always run it in a
  temporary directory.
- Both run LaTeX themselves for alignment, and **the alignment pass needs
  `tlatex.sty` on TeX's search path** (`TEXINPUTS`). The style exists only
  inside the jar, with CRLF line endings. `tlaplus-tex-style-file`
  regenerates it from the text TLATeX inlines into stand-alone output,
  between `\usepackage{latexsym}` and `\begin{document}`, and verified it
  byte-identical apart from line endings.
- Images: `standalone` class in a minipage, then `latex` + `dvisvgm
  --no-fonts --exact-bbox` for SVG or `pdflatex` for PDF. LaTeX exports
  can't include SVG.
- Org LaTeX exports get the style inlined by
  `tlaplus-ob-latex-inline-style` (ending with `\makeatother`), unless the
  document already loads `tlatex`.

### Org Babel

- Results are plain Babel results, so `:cache` works with no special
  support. Exports reuse cached results.
- `:file` needs `file` in `:results`. The execute function writes the file
  and returns nil, and Babel inserts the link.
- Fragments are wrapped in a module. Report positions minus
  `tlaplus-ob--wrapped-lines`.
- A `tlaplus-cfg` block without `:spec` is data. Evaluating it returns nil,
  so `org-babel-execute-buffer` doesn't fail on it.
- The `tla` → `tlaplus-mode` entry in `org-src-lang-modes` exists only once
  `ob-tlaplus` is loaded.

### AUCTeX

- Setup is opt-in: users add `tlaplus-auctex-setup` to `LaTeX-mode-hook`.
  Loading the package must not change AUCTeX (MELPA discourages
  activation on load), and package-lint discourages
  `with-eval-after-load`. AUCTeX runs the hook before it applies a
  document's styles, so the style hook is in place for
  `\usepackage{tlatex}`. Setup must stay idempotent.
- The `tla`/`pcal`/`ppcal` environments are verbatim
  (`LaTeX-verbatim-environments-local`), so AUCTeX does not treat TLA+ as
  LaTeX.

### Tree-sitter

- Queries are compiled when the mode starts (`tlaplus-ts-font-lock-settings`
  is a function), so loading the file without the grammar is harmless. Node
  names must exist in the grammar version in nixpkgs (tree-sitter-tlaplus
  1.5.0); an unknown node signals at mode start. Check names with
  `treesit-query-compile`. The grammar parses PlusCal inside block comments,
  so only `block_comment_text` gets comment face.
- `emacs -Q` skips the site files that register grammars, so tests read
  `TLAPLUS_TREESIT_DIR`.

### Apalache

- **Packaging:** the release is one platform-independent jar plus a bash
  launcher that runs `java` from `PATH`. The flake wraps it with JDK 25
  (upstream's recommendation) and pins the tarball's hash, which equals
  the published `sha256sum.txt`. Don't use the cosmos.nix flake. The
  bundled Z3 works on aarch64-darwin.
- **Command line:** subcommand first, `--opt=value` options, **options
  before the spec** (otherwise it prints its usage and exits 1). Checkers
  that aren't TLC-shaped use `:invocation` (backend), and
  `tlaplus-merge-arguments` understands `--opt=value`. Apalache always
  needs `--out-dir`, or it writes `_apalache-out/` into the working
  directory, hence `:metadir always`.
- **Exit codes:** 0 pass (bounded), 12 counterexample (invariant *or*
  deadlock), 120 type error, **255 for parse errors, missing annotations
  and assignment errors** (the documentation says 150 for parse). Output
  lines end with padded tags like ` I@16:49:27.857`; strip them
  (`tlaplus-apalache-clean-output`). Error lines carry ` E@`.
- **Violations name verification conditions, not invariants:**
  `state invariant 1 violated` counts conditions, and an invariant that is a
  conjunction yields several. Map indices through the "verification
  conditions from the invariant X" / "VCGen produced N" pairs
  (`tlaplus-apalache--condition-owners`).
- **Counterexamples** are files (`violationN.tla`, `.itf.json`, ...) named
  in "Check the trace in:". The checker's `:report` hook reads them before
  the run directory is deleted.
- **Modules:** Apalache searches only the spec's directory and its bundled
  standard library (`TLA_PATH` was dropped; `-DTLA-Library` is ignored).
  Library modules are staged with symlinks (`tlaplus-apalache--stage`),
  and so are the siblings of a Flymake copy.
- **`--init` is ignored when the configuration has `SPECIFICATION`:** the
  initial predicate comes from the config. The inductive checks write a
  config with `INIT`/`NEXT`, derived from `Spec == Init /\ [][Next]_v` when
  needed. Getting this wrong silently checks from `Init` and passes. The
  tests use a deliberately non-inductive invariant to catch it.
- **An inductive invariant used as `--init` must assign every variable**
  (`x \in S` / `x = e`); otherwise "x' is used before it is assigned"
  (exit 255). The convention is `IndInv == TypeOK /\ ...`.
- **Type checking:** `[File.tla:L:C-L:C]: message` (1-based, inclusive, like
  SANY), and "Typing input error: Expected a type annotation for VARIABLE
  x" without a location (placed on the declaration). Parse errors have no
  location, so SANY remains the parser and Apalache runs as a second
  Flymake backend, only in annotated buffers.

### The disposable session (`nix run .#try`)

- `packages.try` is `tlaplus-emacs`, a wrapper around an Emacs carrying the
  MELPA build (`packages.melpa`), AUCTeX, better-defaults (loaded first in
  init.el so the no-droppings settings override it) and the grammar, with `tlaplus18`,
  Apalache and TeX Live on PATH. The configuration is in
  `nix/try/{early-init,init}.el` and the tour in `examples/`. Neither is
  part of the MELPA package.
- Isolation: `--init-directory` (Emacs 29+) points `user-emacs-directory` at
  the session directory, which also holds `TMPDIR`, `XDG_*_HOME`,
  `TEXMFVAR` and the tour's writable copy. A trap removes it on exit.
  dvisvgm writes `~/.cache/dvisvgm` unless `XDG_CACHE_HOME` is set: tools
  have their own caches, so redirect them. The init turns off backups,
  auto-saves, the auto-save list and lockfiles.
- The tour (`examples/README.org`) leads with passing results. Steps 1 to 6
  all pass, and failures appear only in "Finding bugs", announced as
  expected. Every model in `examples/` passes as shipped (so `C-c + s` is
  green), and `Transfer.tla` ships translated. Its blocks are named, and
  `check.el` runs each and asserts the outcome the text promises, so keep
  the two in step. The tour's blocks run without confirmation prompts
  (`tlaplus-try--confirm-p`, limited to the demo directory), and
  `#+startup: indent` nests it visually.
- `checks.try` runs the session headlessly under an empty `HOME`. Batch
  mode skips init files, so `nix/try/check.el` loads the session's init
  first. It edits and saves a demo file, runs the doctor, then asserts
  `HOME` is still empty and no session directory remains. Test for
  leftovers with an explicit existence check, not a bare `ls` glob.

### The manual

- `doc/tlaplus.texi` is tested against the code
  (`test/tlaplus-info-test.el`). Every `@findex` and `@vindex` must name
  something defined, and the keys it lists must be bound. Index new
  commands and options there when you add them, and update the text when
  behaviour changes.
- Check external links before adding them (`curl -sL -o /dev/null -w
  '%{http_code}'`). Two had moved when the manual was written.
- MELPA compiles `.texi` into `.info` with a `dir` entry. Nix-provided
  Emacs does not activate packages, so `tlaplus-info` also looks beside
  the package, and the try session adds that directory to
  `Info-directory-list`.

### Doctor

- The probes are the package's *runtime* contract: what each integration
  must do for features to work, not full conformance. When you add a
  backend or a behaviour the package relies on (a message it parses, a
  location format), add a probe there too, so users can see when their
  installation lacks it.
- The probe spec is annotated for Apalache; TLC ignores the comments. It
  has 3 states, `Small` is violated at x = 2, and the library probe needs
  `tlaplus-library-path`. Checkers get no extra arguments (Apalache
  rejects TLC options).
- The selected tool is probed as configured, Nix fallback included.
  Others only if installed (never fetched). An error inside a probe is a
  `fail` finding, never an aborted report.
- `checks.doctor` runs `make doctor` in the sandbox: the whole stack, end to
  end, as a user would.

## Verifying changes

```sh
scripts/nix-run                          # make check: compile (warnings are errors), checkdoc, package-lint, ERT on Emacs 31
NIX_SHELL=emacs30 scripts/nix-run        # the same on Emacs 30, the floor
NIX_SHELL=tla-rs scripts/nix-run make conformance   # implementations against TLA+ 1.8
make doctor                              # (in a Nix shell) the installed tools, probed as users would
nix run .#try                            # the disposable, provisioned Emacs users evaluate with
nix flake check -L                       # everything, sandboxed, plus the MELPA-style build
scripts/nix-run scripts/melpa-rehearsal  # (network) upstream package-lint, MELPA's build of the recipe, a clean install; CI runs it on main and weekly
```

- Tests that need tools (TLC, SANY, TeX, dvisvgm, AUCTeX, grammar, tla-rs)
  skip when they are missing. Outside the Nix shell a "green" run may test
  little, so read the skip list. `TLAPLUS_CONFORMANCE_REQUIRE="tlc sany
  tla-rs"` turns missing implementations into failures.
- `make` uses `EMACS`, which may be inherited from an enclosing Emacs. The
  flake shells set it explicitly.
- Never leave files in `test/fixtures`; several tests assert this.

## Working conventions

- **Branches.** Work on a branch and fast-forward `main` when every check
  passes. There is no remote yet; if one appears, keep the branch current
  with it.
- **Commits.** Conventional, small and coherent: `feat(scope):`,
  `fix(scope):`, `test(...)`, `build(nix)`, `docs`, `refactor`. Explain *why*
  in the body, especially for bugs, describing how they show up. Each
  commit should compile.
- **Third-party implementations are untrusted code.** Building or running a
  new one (for conformance) needs the user's explicit approval. Reading
  their documentation is fine.
- **Recording expectations.** Record them from `tlaplus18` (sanitize paths,
  pids and seeds in recorded output). Don't weaken a conformance assertion
  to fit an implementation. Either the difference is inessential (as with
  the wording of liveness messages, accepted in both forms), or it goes into
  `tlaplus-conformance-known-divergences` with the reason.
- **This host's shell** (zsh) has broken `make` and `diff` functions,
  `noclobber` (use `>|`) and `nomatch` (an unmatched glob aborts a `&&`
  chain). Use `/usr/bin/make`, or `scripts/nix-run`, which uses bash.

## Integration roadmap: other implementations

**Maturity comes first.** An implementation becomes a default only once it
has a track record: years rather than weeks, more than one maintainer, a
release cadence you can pin to, and its own conformance testing. Until
then it is opt-in, labelled experimental, pinned to one release in the
flake, and every bump goes through `make conformance` deliberately (never
"latest"). The Java tools in `tlaplus18` stay the defaults and the
contract. As of December 2026 only TLC itself and Apalache are mature.

| Implementation | Interface | Status |
|---|---|---|
| **everystate** (mattzcarey, Rust, MIT; 1 month, 1 maintainer, about 1,260 stars, near-daily releases) | `everystate [TLC options] SPEC`; module path as a `-DTLA-Library=a:b` argument; TLC exit codes; `-metadir` accepted and ignored; `everystate pcal` (pcal.trans 1.12); `everystate conform` (trace validation) | **Integrated, experimental**, pinned at 0.4.9 (checker and translator). Matches TLC 1.8 on every checker case. Its translations list `pc` first (pcal.trans 1.12) and check alike. It follows a recent TLC development build, so expect 1.8 differences in new areas (e.g. `UNION S \cup T` is a precedence error). The most likely to mature. |
| **tla-rs** (bbcvc, Rust, MIT; 5 weeks, 1 maintainer, quiet since 20 Nov) | TLC command line, `-library`, TLC exit codes; SANY report via `tla2sany.xml.XMLExporter` | **Integrated, experimental**, pinned at 0.3.0 (checker and parser). 2 recorded divergences. It proved the backend interface; if everystate matures, this can be dropped. |
| manyan (soasme, C11) | TLC-style; `-lint` | **Not pursued**: extreme churn (about 1,400 commits and 39 releases in 5 weeks, by one author). Revisit only if it settles and gains maintainers. |
| **diodor** (enode, Rust, MIT) | `diodor check [TLC options]`, built for TLC v1.8.0 parity, drop-in shim scripts | Candidate: the `check` subcommand goes first in its argument variable (`tlaplus-merge-arguments` keeps non-option words in order). |
| **tlz** (nevindra, Zig, MIT) | TLC-style flags, TLC exit codes, exit 98 = incomplete (timeout) | Candidate. Its classifier must map 98. Compilation needs Zig. |
| **tla-mc** (ddalton, Rust, MIT) | TLC-style; exit 2 for errors; modules via `-lib` | Possible: the default classifier already treats 2 as error. |
| fasttlc (danialhasan) | "Drop-in", built on everystate | Licence unclear; wait. |
| tlaplusplus (zoratu, Rust, GPL-3.0) | Its own command line | Possible with a custom classifier and arguments. |
| **Apalache** (apalache-mc, Scala/JVM, Apache-2.0; 11 years, 46 contributors) | `typecheck`, `check` (bounded, SMT), `simulate`; see the Apalache section above | **Integrated, mature**, pinned at 0.63.0 and in every toolchain: `apalache`/`apalache-simulate` checkers, Snowcat Flymake backend, inductive invariants, Babel `:length`/`:action inductive`. Not held to the TLC contract (bounded semantics); it has its own tests in `test/tlaplus-apalache-test.el`. |
| Quint, TLAPS, tla-lean | Other language / proofs / early | Out of scope for checkers. TLAPS could be a "prover" integration later. |

The mechanics of adding one are in CONTRIBUTING.md.
