EMACS ?= emacs
BATCH = $(EMACS) -Q --batch -L .

.PHONY: all grammars compile test clean

all: compile test

# Installs into ~/.emacs.d/tree-sitter
grammars:
	$(BATCH) -l bsl-ts-mode -f bsl-ts-install-grammars

compile:
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile bsl-ts-mode.el

test:
	$(BATCH) -l test/bsl-ts-mode-tests.el -f ert-run-tests-batch-and-exit

clean:
	rm -f *.elc
