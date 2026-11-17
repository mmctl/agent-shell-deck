# Development tasks for agent-shell-deck.
#
# Dependencies are looked up in DEPS_DIR (default .dev/), which must
# contain checkouts of agent-shell, acp.el, shell-maker and, for `lint',
# package-lint.  `make deps' clones them from GitHub.

EMACS    ?= emacs
DEPS_DIR ?= .dev
DEPS     := agent-shell acp.el shell-maker package-lint
LOAD     := -L . -L test $(foreach d,$(DEPS),-L $(DEPS_DIR)/$(d))
BATCH    := $(EMACS) -Q --batch --eval '(setq load-prefer-newer t)' $(LOAD)

SRCS  := $(filter-out %-autoloads.el,$(wildcard agent-shell-deck*.el))
TESTS := $(wildcard test/*-test.el)

.PHONY: all deps compile lint checkdoc package-lint test clean

all: compile lint test

deps:
	mkdir -p $(DEPS_DIR)
	test -d $(DEPS_DIR)/agent-shell  || git clone https://github.com/xenodium/agent-shell.git $(DEPS_DIR)/agent-shell
	test -d $(DEPS_DIR)/acp.el       || git clone https://github.com/xenodium/acp.el.git $(DEPS_DIR)/acp.el
	test -d $(DEPS_DIR)/shell-maker  || git clone https://github.com/xenodium/shell-maker.git $(DEPS_DIR)/shell-maker
	test -d $(DEPS_DIR)/package-lint || git clone https://github.com/purcell/package-lint.git $(DEPS_DIR)/package-lint

compile: clean
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(SRCS)

checkdoc:
	$(BATCH) --eval '(progn (dolist (f command-line-args-left) (checkdoc-file f)) (setq command-line-args-left nil) (when (get-buffer "*Warnings*") (kill-emacs 1)))' $(SRCS)

package-lint:
	$(BATCH) -l package-lint -l package-lint-offline \
	  --eval '(setq package-lint-main-file "agent-shell-deck.el")' \
	  -f package-lint-batch-and-exit $(SRCS)

lint: checkdoc package-lint

test:
	$(BATCH) $(foreach t,$(TESTS),-l $(t)) -f ert-run-tests-batch-and-exit </dev/null

clean:
	rm -f *.elc test/*.elc
