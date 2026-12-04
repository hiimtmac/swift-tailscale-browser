# Package entry points; `make help` lists them. CI runs exactly these targets
# after installing the toolchain, Node and the browsers, so every CI job
# reproduces locally. The library targets ordinary Wasm in the browser, so it
# has no host build or test; the browser suite is its test.
CORE ?= ../swift-tailscale
PYTHON ?= python3
# Build parallelism: unset uses each tool's default; JOBS=N (or SWIFT_TAILSCALE_JOBS)
# limits swift, cargo and go builds, including those the scripts run.
JOBS ?= $(SWIFT_TAILSCALE_JOBS)
ifneq ($(JOBS),)
export SWIFT_TAILSCALE_JOBS := $(JOBS)
endif
JOBS_FLAG := $(if $(JOBS),--jobs $(JOBS))
ARGS ?=
# Browser engine for the suite: firefox or webkit through the pinned Playwright
# below, or chromium through CHROMIUM_PATH (a Chromium executable).
BROWSER ?= firefox
PLAYWRIGHT_VERSION := 1.48.2
SCRATCH := $(CURDIR)/.build/wasm-browser
PLAYWRIGHT := $(SCRATCH)/playwright/node_modules/playwright
SUITE_ENV := SWIFT_TAILSCALE_BROWSER_ENGINE=$(BROWSER) SWIFT_TAILSCALE_PLAYWRIGHT_MODULE=$(PLAYWRIGHT)
CONTAINER_PACKAGES := nodejs npm
include $(CORE)/scripts/wasm.mk $(CORE)/scripts/container.mk

.DEFAULT_GOAL := help
.NOTPARALLEL:
.PHONY: help build browsers test test-network test-wasm-networking lint format docs docs-contributor

help: ## List targets
	@awk -F':.*## ' '/^[a-z][a-z-]*:.*## / { printf "make %-16s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
	@printf '\nVariables: JOBS=%s (empty: tool default) BROWSER=%s ARGS=<extra arguments>\n' '$(JOBS)' '$(BROWSER)'

build: wasm-sdk ## Build the browser validation package for Wasm (links core sources from CORE)
	$(PYTHON) Validation/WasmBrowser/prepare-core-links.py --core "$(abspath $(CORE))"
	swift package --package-path Validation/WasmBrowser --scratch-path "$(SCRATCH)/build" \
	  --swift-sdks-path "$(WASM_SDKS)" --swift-sdk swift-$(WASM_SDK_VERSION)-RELEASE_wasm \
	  $(JOBS_FLAG) --disable-experimental-prebuilts -Xcxx -fno-exceptions \
	  js -c release --no-optimize --default-platform browser --output "$(SCRATCH)/Package" $(ARGS)
	cp Validation/WasmBrowser/package-lock.json "$(SCRATCH)/Package/package-lock.json"
	npm ci --prefix "$(SCRATCH)/Package" --ignore-scripts --no-audit --no-fund

browsers: ## Install the pinned, isolated Playwright and its BROWSER engine (with system dependencies)
	npm install --prefix "$(SCRATCH)/playwright" --no-save --no-audit --no-fund playwright@$(PLAYWRIGHT_VERSION)
	cd "$(SCRATCH)/playwright" && npx --no-install playwright install --with-deps $(BROWSER)

test: build ## Offline browser protocol suite (Playwright, BROWSER=...)
	env SWIFT_TAILSCALE_EXPECT_TLS=1 $(SUITE_ENV) node Validation/WasmBrowser/run-browser.cjs

test-network: build ## The browser suite against public relays and the network fixtures
	env SWIFT_TAILSCALE_EXPECT_HTTP2=1 SWIFT_TAILSCALE_EXPECT_TLS=1 $(SUITE_ENV) \
	  node Validation/WasmBrowser/run-browser.cjs --network

# JavaScriptKit Fetch/WebSocket transports under Node, without a browser.
test-wasm-networking: wasm-sdk ## Ordinary-Wasm networking probe under Node (Validation/WasmNetworking)
	env -u JAVASCRIPTKIT_EXPERIMENTAL_EMBEDDED_WASM swift package --package-path Validation/WasmNetworking \
	  --scratch-path "$(SCRATCH)/networking-build" \
	  --swift-sdks-path "$(WASM_SDKS)" --swift-sdk swift-$(WASM_SDK_VERSION)-RELEASE_wasm \
	  $(JOBS_FLAG) --disable-experimental-prebuilts \
	  js -c release --no-optimize --default-platform node --output "$(SCRATCH)/networking" $(ARGS)
	cp Validation/WasmNetworking/package-lock.json "$(SCRATCH)/networking/package-lock.json"
	npm ci --prefix "$(SCRATCH)/networking" --ignore-scripts --no-audit --no-fund
	node Validation/WasmNetworking/run.mjs "$(SCRATCH)/networking"

lint: ## Strict swift-format lint of every tracked Swift tree
	swift format lint --strict --recursive Sources Validation
	swift format lint --strict Package.swift

format: ## Format every tracked Swift tree in place
	swift format format --in-place --recursive Sources Validation
	swift format format --in-place Package.swift

docs: wasm-sdk ## Public DocC archive (built with the Wasm SDK)
	SWIFT_WASM_SDKS_PATH="$(WASM_SDKS)" $(PYTHON) $(CORE)/scripts/docs.py consumer --wasi --package-path "$(CURDIR)" $(ARGS)

docs-contributor: wasm-sdk ## DocC archive including package declarations
	SWIFT_WASM_SDKS_PATH="$(WASM_SDKS)" $(PYTHON) $(CORE)/scripts/docs.py contributor --wasi --package-path "$(CURDIR)" $(ARGS)
