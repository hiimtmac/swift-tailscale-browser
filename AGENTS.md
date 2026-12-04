# Agent and contributor rules

This file is the short form of this package's rules for coding agents and contributors. Also read [CONTRIBUTING.md](CONTRIBUTING.md) and the core [contributing guide](https://github.com/hiimtmac/swift-tailscale/blob/main/CONTRIBUTING.md).

## Package

`TailscaleBrowser` enrolls a browser node and makes HTTPS requests over tailnet relays, compiled to WebAssembly with the Swift 6.4 Wasm SDK and JavaScriptKit. It is experimental and relay-only: browsers have no UDP.

`Sources/` holds the browser module; `Validation/` the Playwright-driven browser protocol suite (`WasmBrowser`) and the ordinary-Wasm networking probe. The module links core sources from the sibling [swift-tailscale](https://github.com/hiimtmac/swift-tailscale) checkout; keep shared protocol behavior in core.

## Package-specific rules

- Consumers depend on the reviewed `hiimtmac/swift-nio-ssl` fork pinned by exact revision, mirrored in the consuming application's package (`Validation/WasmBrowser` and the examples' `wasm` package). Never configure that mirror at this library's root. Change the pin only together with the mirrors, lockfiles, consumers and `BrowserProviderSetup.md`.
- This package has no tagged releases; its README tells consumers to pin an exact revision. Keep that guidance and the provider article in step.
- Control and relay reconnects use the documented browser backoff (immediate, then 250 ms doubling to 30 s, reset after 10 s of uptime); keep it unless a measured problem says otherwise.
- The Swift 6.4.x Wasm SDK and Swift Collections disagree on `_swift_stdlib_immortalize`, so creating an empty `Deque` traps on WASI. Keep the reproducer and removal condition in `BrowserProviderSetup.md` until a clean link prints `7`.

## Ask before

- adding `unsafe` code, a dependency, or a public API change;
- introducing a behavior that differs from the reference or the framework's own conventions without a demonstrated need;
- changing a reviewed provider or fork pin;
- weakening a language setting, a benchmark guard or baseline, or a test assertion;
- skipping a required check.

## Swift rules

The core [coding policy](https://github.com/hiimtmac/swift-tailscale/blob/main/docs/CODING.md) is binding here too; this is its short form.

- Swift 6 language mode, complete concurrency checking, strict memory safety and the `Lifetimes` experimental feature; Swift 6.4 minimum. Never use `@unchecked Sendable`, `nonisolated(unsafe)`, `@preconcurrency`, unsafe lifetime overrides, `unsafeFlags` or diagnostic-silencing flags. Fix the design; if that seems impossible, stop and ask.
- No `unsafe` code without maintainer agreement and a measured need.
- Structured concurrency: child tasks in task groups, no unstructured `Task {}` or `Task.detached` except at a documented top-level entry point, no Dispatch, completion handlers or Combine. Timers, timeouts and retries take an injected `Clock`; public convenience entry points supply `ContinuousClock`.
- Prefer `NIOAsyncChannel` over futures; await futures with `get()` or `getAbandoningOnCancel()`, never `wait()`.
- `Mutex` and `Atomic` for synchronization; `Span`/`RawSpan` and `InlineArray` over unsafe pointers, `Data` and temporary arrays for bytes.
- Typed throws. Untyped `throws` only where the framework's protocol or closure requires it. Propagate errors to the owner; a tolerated failure uses `do`/`catch` with the reason, or `try?` with the reason in a comment above it when the catch would hold only that comment. Preserve the original error through cleanup.
- Swift-native public API: async/await, `AsyncSequence`, typed throws, initializers with defaults, cooperative cancellation; no builder chains or `Result` returns. Public names must not collide with the framework's own types; qualify an ambiguous name as `Module::Name`, never `Module.Name`.
- Import Foundation as `PlatformFoundation` and the C library as `PlatformLibc` (products of `swift-tailscale`), not `Foundation`, `FoundationEssentials`, `Glibc` or `Darwin`.
- Logging follows swift-log library practice: never construct `Logger(label:)`; accept `logger: Logger = .current` and log at `info` or below.
- Prefer instance methods and extensions with a natural receiver; one substantive type per file; each parameter of a multi-parameter declaration on its own line. `swift format` owns layout.
- Swift Testing only (`@Test`, `#expect`), not XCTest. Timing-dependent tests use a manual clock.
- Every Swift file except manifests, generated sources and DocC examples starts with the `// Copyright (c) Tailscale Inc & AUTHORS` / `// SPDX-License-Identifier: BSD-3-Clause` header. Ported code keeps its original notices, and upstream license texts go in `THIRD-PARTY-NOTICES.md`.
- Dependencies are pinned in `Package.swift`: forks by exact revision, other packages by reviewed ranges. A library's lockfile never reaches its consumers, so the package tracks no `Package.resolved`.
- Sibling `swift-tailscale` packages are `.sibling("…")` requirements on their GitHub `main`; `TAILSCALE_LOCAL_DEPS=1` builds the checkouts beside this one instead.

## Checks

The `Makefile` includes the shared targets from a `swift-tailscale` checkout beside this one (`../swift-tailscale`; override with `CORE=…`) and needs the Wasm SDK (`SWIFT_WASM_SDKS_PATH`). For every code change:

```sh
make build browsers test   # Wasm build, pinned Playwright browsers, offline browser suite (BROWSER=...)
make lint
```

Add `make test-network` when relay or control behavior changes and `make test-wasm-networking` for ordinary-Wasm networking. Report exactly what ran and in which browsers; keep failed results. A change that needs a matching core change lands together with it.

## Documentation

Public documents describe the current design and why it was chosen: no task numbers, approval dates or work history. Keep DocC articles next to the code they describe and links working from a fresh clone.
