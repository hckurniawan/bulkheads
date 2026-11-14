# bulkhead has no build step: these targets only call the repository's scripts,
# which also work without make.

.PHONY: help test install
.DEFAULT_GOAL := help

# Lists the targets: every `<target>: ## <text>` line in this file, in order.
help: ## List these targets
	@awk -F ':.*## ' '/^[a-z-]+:.*## / {printf "  make %-9s %s\n", $$1, $$2}' $(MAKEFILE_LIST)
	@echo
	@echo '  make test ONLY="deps lint"   run only tests/deps.test.sh and tests/lint.test.sh'
	@echo '  make test VERBOSE=1          print a line per case instead of a dot'

# Run every test file, or only some: make test ONLY="deps lint"
# One character per case by default; make test VERBOSE=1 prints a line per case.
test: ## Run the tests
	tests/run $(if $(VERBOSE),-v) $(ONLY)

# Install bulkhead from this checkout, which is then used in place (see install.sh).
install: ## Install bulkhead from this checkout, used in place
	./install.sh
