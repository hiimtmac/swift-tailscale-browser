# Safari acceptance handoff

Status: both commands below pass on macOS 27.2 with Safari 27.2. The protocol run passes every asserted group with zero remaining handles; the demo run counts one increment per POST (1–6) across idle reconnect, transport recovery, simulated page resume, second-tab exclusion and key-free reload. In that run startup took 297 ms, Wasm linear memory grew from 39,452,672 to 40,894,464 bytes, and the three setup-inclusive 589,824-byte HTTPS samples took 189, 161 and 155 ms. The adapter's syntax can be checked on Linux, but its WebDriver behavior and the Swift/Wasm workloads must run on an actual macOS host with Safari. Linux WebKit results do not satisfy this gate.

Use the same repository revision and packaged Wasm/JS artifacts validated on Linux. Transfer `.build/wasm-browser/Package` (including its pinned npm runtime) to the same relative path on the Mac, or reproduce the official-SDK build in the [main runbook](README.md). The package contains test fixtures; the public protocol run needs no enrollment key. Record the Wasm SHA-256, Node version, macOS version and actual Safari version alongside the result.

Enable Safari's **Allow Remote Automation** setting in its developer menu. In one terminal start the macOS-provided driver:

```sh
/usr/bin/safaridriver --port 4444
```

From this package's root, run the existing assertions through real Safari:

```sh
SWIFT_TAILSCALE_BROWSER_ENGINE=safari SWIFT_TAILSCALE_EXPECT_HTTP2=1 SWIFT_TAILSCALE_EXPECT_TLS=1 \
  SWIFT_TAILSCALE_BROWSER_MEASURE=1 \
  node Validation/WasmBrowser/run-browser.cjs --network
```

`SWIFT_TAILSCALE_SAFARI_WEBDRIVER` can select another local driver port. The adapter requires macOS, requests the `safari` browser capability, reports its actual version and deletes its own automation session on exit. It does not terminate the caller's driver. No Playwright installation or relaxed browser TLS/CORS setting is involved.

The command must pass production HTTPS streaming above 64 KiB, IPv6, chunked upload, slow-consumer backpressure, early-response upload cancellation, the existing protocol/TLS/HTTP2 checks, reload identity continuity, corrupt-storage preservation and zero socket handles. Save all three setup-inclusive HTTPS measurement samples and Wasm linear-memory capacity. The automatic process-tree RSS sample is Linux-only; record macOS process memory separately with its method and units, or mark it unavailable. A missing check or timeout is a failure.

For actual demo acceptance, also transfer the rebuilt `../swift-tailscale-examples/wasm/Package` and the corresponding demo sources, run an authorized HTTPS counter peer, and set `SWIFT_TAILSCALE_BROWSER_TAILNET_AUTH_FILE` to the local enrollment-key file and `SWIFT_TAILSCALE_BROWSER_TAILNET_DNS` to that peer's exact DNS name. Then run:

```sh
SWIFT_TAILSCALE_BROWSER_ENGINE=safari \
  node Validation/WasmBrowser/run-browser.cjs --demo --network
```

Safari owns its automation profile, so the Chromium retained-profile option is not applicable. The command verifies key-free reconnect/reload within its session, real second-tab exclusion and lease release, simulated page resume, transport recovery and one counter increment per submitted POST. Physical sleep/wake and a real network transition remain additional manual checks: observe reconnection after resuming, submit a new operation, verify its result, then disconnect and verify zero handles. An operation interrupted during a POST must be reconciled at the server before any application retry.

The separate-profile Headscale fixture remains a Linux Chromium/Firefox check; this Safari adapter deliberately rejects that unsupported driver operation. Report the Safari cells individually and only with actual results. Preserve failures and the distinction between synthetic page events and physical suspension.
