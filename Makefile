# tlaplus.el -- build, test and lint with a plain `emacs -batch'.
#
# Everything here works with any Emacs 30+ on PATH.  For a fully
# reproducible environment (Emacs, package-lint, tree-sitter grammar and
# the TLA+ 1.8 tools) use `scripts/nix-run make <target>' or `nix flake check'.

EMACS ?= emacs
BATCH  = $(EMACS) -Q --batch --eval "(setq load-prefer-newer t)" -L .

SRCS  := $(filter-out %-pkg.el %-autoloads.el,$(wildcard *.el))
TESTS := $(wildcard test/*-test.el)
ELCS  := $(SRCS:.el=.elc)

.PHONY: all check compile test conformance doctor lint checkdoc package-lint autoloads clean

all: check

check: compile lint test

compile: clean
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' \
	  -f batch-byte-compile $(SRCS)

autoloads:
	$(BATCH) --eval '(loaddefs-generate "." "tlaplus-autoloads.el" nil nil nil t)'

test:
	$(BATCH) -L test -l test/tlaplus-test-helper.el \
	  $(addprefix -l ,$(TESTS)) -f ert-run-tests-batch-and-exit

# Only the checks of each TLC/SANY implementation against TLA+ 1.8 (see
# test/tlaplus-conformance-test.el); TLAPLUS_CONFORMANCE_REQUIRE="tlc tla-rs"
# fails instead of skipping when one of them is missing.
conformance:
	$(BATCH) -L test -l test/tlaplus-test-helper.el -l test/tlaplus-conformance-test.el \
	  --eval '(ert-run-tests-batch-and-exit (quote (tag tlaplus-conformance)))'

# Probe the installed TLA+ tools the way the package uses them.
doctor:
	$(BATCH) -l tlaplus -f tlaplus-doctor-batch

lint: checkdoc package-lint

checkdoc:
	$(BATCH) -l test/tlaplus-lint.el -f tlaplus-lint-checkdoc $(SRCS)

package-lint:
	$(BATCH) -l test/tlaplus-lint.el -f tlaplus-lint-package $(SRCS)

clean:
	rm -f $(ELCS) tlaplus-autoloads.el
