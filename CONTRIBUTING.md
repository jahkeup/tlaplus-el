# Contributing to tlaplus.el

Thanks for helping. This file covers the workflow. Read
[AGENTS.md](AGENTS.md) too: it explains the design and lists the traps
that this code base has already fallen into.

## Setting up

Everything comes from the Nix flake, so no global installs are needed:

```sh
scripts/nix-run make check               # Emacs 31: compile, checkdoc, package-lint, ERT
NIX_SHELL=emacs30 scripts/nix-run make check
NIX_SHELL=tla-rs scripts/nix-run make conformance
nix flake check -L                       # all of the above, sandboxed, plus a MELPA-style build
```

The dev shells provide Emacs (31 and 30), package-lint, AUCTeX, the
tree-sitter grammar (`TLAPLUS_TREESIT_DIR`), the TLA+ 1.8 tools
(`tlaplus18`), TeX Live with `dvisvgm` and `standalone`, and, in the `tla-rs`
shell, tla-rs.

Without Nix, `make check` works with any Emacs 30+ on `PATH`. Tests whose
tools are missing are skipped, so check the list of skipped tests before
trusting a green run.

## Changes

- **Emacs 30.1 is the floor.** Don't use newer functions without a
  fallback; package-lint checks this. Write rx sets as `(in ...)`, since
  package-lint reads `(any ...)` as the Emacs 31 function.
- **No new dependencies.** Optional integrations go in their own autoloaded
  files and must not load the package they integrate with until the user
  does.
- **Naming.** Everything is prefixed `tlaplus-`, and internal names use
  `tlaplus--`. The only exceptions are names that Org Babel dictates
  (`org-babel-execute:tlaplus`, ...).
- `lexical-binding: t`. Docstrings pass checkdoc (on Emacs 30 and 31),
  and the compile treats warnings as errors.
- **File headers.** Every package file has the copyright line, `Author:`,
  the GPL boilerplate above `;;; Commentary:` and, when written with AI
  assistance, `;; Assisted-by: AGENT:MODEL` below `Author:`, as MELPA
  asks. Copy the header of an existing file.
- **Nothing happens on load.** Loading the package or its autoloads only
  registers modes and commands. Hooks into other packages, external
  programs and network access (such as Nix) are the user's to enable.
- **Prefer existing Emacs mechanisms** (compilation-mode, Flymake,
  `project.el`, Babel, AUCTeX hooks) to new UI.
- **Check local-variable safety.** A new option that chooses programs or
  their arguments must not be `:safe`. Add a `safe-local-variable-p` test.
- **Leave the user's tree clean.** Scratch files go to temporary
  directories that are removed even on error.

## Tests

- ERT, one file per source file in `test/`, plus
  `test/tlaplus-conformance-test.el`. Shared helpers are in
  `test/tlaplus-test-helper.el`: temporary directories, tool-availability
  predicates, a private TLATeX style cache.
- Test the failure modes as well as the happy path: missing tools,
  unknown names, remote paths where practical, killed runs.
- **Stand-ins.** For pipeline tests, a shell script on `exec-path` can
  replay recorded output (`tlaplus-backend-test-with-programs` in
  `test/tlaplus-backend-test.el`). Make
  it as strict about argument order as the real tool; a lenient stand-in
  hid a real bug once.
- **Recorded output.** Fixtures in `test/fixtures/output` (TLC) and
  `test/fixtures/sany` were recorded from `tlaplus18`. When re-recording,
  replace absolute paths, pids and seeds as the existing files do.
- **Indentation.** Indentation tests are fixed points: write the expected
  layout, and the test strips and re-indents it.
- Tests must not leave files in `test/fixtures`.

## Adding a model checker

A checker that follows TLC's command line, messages and exit codes needs
only a definition in `tlaplus-backend.el`:

1. Add the program to `tlaplus-tool-programs` with a nil Java class, e.g.
   `(everystate "everystate" nil)`.
2. Add a `defcustom` for its default arguments, e.g. `("-workers" "auto")`.
   Remember that model `:args` replace options with the same name rather
   than adding to them.
3. Define it with `tlaplus-define-checker`:
   - `:library` says how module directories are passed:
     `#'tlaplus-library-java-property` (the JVM property, the default),
     `(tlaplus-library-flag "-library")` (one flag per directory), or a
     function returning `(:args ARGS :env ENV)`, for instance a single
     `-DTLA-Library=a:b` argument;
   - `:metadir` says whether it takes `-metadir`;
   - `:classify` replaces the default classifier if its exit codes or
     messages differ (for example tlz's exit 98, "incomplete");
   - `:error-regexps` adds compilation regexps if its locations aren't TLC's;
   - `:invocation` builds the whole argument list when the command line isn't
     TLC-shaped (subcommands, `--opt=value`), as Apalache's does;
   - `:report` reads artifacts the tool writes into the run directory (such
     as counterexample files) before it is deleted;
   - `:metadir always` gives it a temporary run directory even when the user
     turned TLC's off, for tools that would otherwise write beside the spec.
4. Package it in `flake.nix`, built from pinned source (fixed `hash` and
   `cargoHash` or equivalent), and add a shell and a check that run
   `make conformance` with `TLAPLUS_CONFORMANCE_REQUIRE` naming it.
5. Add it to `tlaplus-conformance-checkers` and run the suite. Fix our side
   when the failure is ours. Otherwise record each real difference in
   `tlaplus-conformance-known-divergences` with the reason; those tests are
   expected failures, so an upstream fix shows up as an unexpected pass.
   Only relax an assertion for an inessential difference that keeps the
   verdict, exit status, counts and trace (for example the property-naming
   wording of liveness errors), and say why in a comment.
6. Document it in README.md and in the table in AGENTS.md.
7. Check that `M-x tlaplus-doctor` probes it (it does for every registered
   checker), and add probes for any behaviour of the tool the package newly
   relies on.

Tools with different semantics (Apalache's bounded, symbolic checking)
aren't held to the TLC conformance contract. Give them their own tests on
recorded output (classification, locations) plus real runs that skip
without the tool, or fail when `TLAPLUS_CONFORMANCE_REQUIRE` names it.

Building and running a third-party implementation runs code we don't
control. Agents need the user's explicit approval first. Weigh maturity
(see the roadmap in AGENTS.md) before proposing one. New implementations
are opt-in and experimental, pinned to one release, and bumped only through
the conformance suite.

## Adding a parser

Define it with `tlaplus-define-parser`. `:arguments` receives the file and
the library arguments, and must place them itself, because some tools pick
their mode from the first argument. `:stream` is `stderr` when standard
error holds the report and standard output holds something else, such as
XML. The report must use SANY's format, which `tlaplus-flymake-parse`
reads. Add the parser to `tlaplus-conformance-parsers`.

## Other integrations

- **PlusCal translators** are defined with `tlaplus-define-translator`.
  `:arguments` maps pcal.trans arguments to the tool's, e.g. prepending a
  subcommand. Add the translator to `tlaplus-conformance-translators`: it must
  translate the fixtures in `test/fixtures/conformance/pcal` exactly as
  TLA+ 1.8 does (or record why not), check to the same verdict and states
  under TLC, and report errors as pcal.trans does.
- **Org Babel**: new actions or header arguments go in `ob-tlaplus.el`, and
  new header arguments into `org-babel-header-args:tlaplus`.
- **TLATeX**: anything that runs `tla2tex.TeX` must run it in a temporary
  directory, with the style on `TEXINPUTS`.

## Commits and branches

- Use Conventional Commits with a scope, e.g. `feat(backend): ...`,
  `fix(flymake): ...`, `test(conformance): ...`, `build(nix): ...`,
  `docs: ...`. The subject is imperative and at most 72 characters. The
  body says why, and for bugs how they show up.
- One logical change per commit, and each commit compiles. Put tests in
  the same commit as the change when you can.
- Work on a branch and fast-forward `main` once `nix flake check` passes.

## Releasing (MELPA)

- The version is in `tlaplus.el` (`Version:` header) and in `flake.nix`.
- `recipes/tlaplus` uses MELPA's default file selection. `test/` and the
  Markdown files stay out; `checks.melpa` builds the package exactly that
  way.
- `scripts/nix-run scripts/melpa-rehearsal` (and with `NIX_SHELL=emacs30`)
  runs MELPA's own workflow. It lints with the latest upstream
  package-lint, builds the recipe from the current commit with a fresh
  MELPA checkout, installs the archive with `package-install-file` into a
  clean Emacs, and checks what users get out of the box
  (`scripts/melpa-smoke.el`): autoloads, modes, the manual, and that
  nothing else is loaded or enabled. It needs the network, so it is not a
  flake check. CI's `melpa` job runs it after the flake checks on every
  push to `main` and weekly, so upstream changes that break the package
  show up without a commit. Run it yourself before changing the recipe.
- The `Package-Requires` line in `tlaplus.el` is the only dependency
  declaration: `((emacs "30.1"))`.
