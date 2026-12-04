# Browser Swift/Wasm protocol validation

This package owns browser regressions and fixture harnesses for the `swift-tailscale-browser` `TailscaleBrowser` library. The standalone Elementary/ElementaryUI `../swift-tailscale-examples/wasm` uses that product to reach the existing `../swift-tailscale-examples/hbserver` Hummingbird HTTPS counter.

The demo accepts an auth key for initial enrollment, stores the exported node identity in localStorage, restores it without a key on reload and calls the same HTTPS `/api/count` endpoint as the iOS demo. The auth key is never persisted. Swift supplies TLS over its userspace TCP stream; browser Fetch and the outer WSS relay connection supply separate transport layers.

The retained checks cover crypto, control enrollment/maps, DERP, WireGuard, routing/filtering, userspace TCP, inner HTTPS and browser lifecycle. Public checks need no auth key; the Headscale harness creates a disposable one. Hosted HB acceptance additionally requires an authorized tailnet identity and peer.

## Package boundary

The separate `swift-tailscale-browser` package owns JavaScript dependencies; the root keeps portable networking behind its Browser support SPI. This standalone package owns browser regressions and their fixture harness. It uses the official Swift 6.4.1 ordinary Wasm SDK, JavaScriptKit 0.63.0 and New Codable 0.1.0 from `hiimtmac/swift-new-codable`, a version-tagged package of Apple's `experimental/new-codable` branch. Its manifest accepts SwiftSyntax `603.0.2..<605.0.0`, so the lockfile selects 603.0.2 alongside JavaScriptKit while native builds keep SwiftSyntax 604.0.0. Project code keeps Swift 6, complete concurrency checking, strict memory safety and Lifetimes. This validation consumer uses BridgeJS exports and therefore requires Extern; the library does not. The adapter exposes `TailscaleBrowser` directly; Elementary dependencies remain in the standalone demo.

The core sources come from a swift-tailscale checkout through links that [`prepare-core-links.py`](prepare-core-links.py) generates from [`core-links.tsv`](core-links.tsv); they are not tracked. The default is the sibling `../swift-tailscale` package, and `--core` selects any other checkout, such as a pinned clone once the packages are separate repositories. Run it before building or after the core adds, removes or renames a linked file; `--check` verifies them.

The standalone regression graph links the root portable `Control`, `DERP`, `Dataplane` and `Transport` targets, plus crypto, packet-filter, tunnel and netstack sources with matching language settings. Native I/O and orchestration belong to separate `*Native` targets and are absent from this graph. Production sources have no source links, forwarding modules or duplicated protocol models. Validation-only links exercise the canonical implementations without publishing test helpers as application API.

The library host is Swift-owned and uses JavaScriptKit directly, without WebAPIKit. `swift-host-fixtures.mjs` supplies browser test doubles only. The one remaining snippet owns the loopback fixture signal and a compile-only function for the async typed-array generator probe. There are no re-exports of library JavaScript or copied host implementations. Host, storage and lifecycle tests run against the actual Swift implementation in the browser package.

New Codable's macros and BridgeJS work together in one consumer: the browser control-key check exercises New Codable decoding alongside BridgeJS exports.

## Persistent browser identity

[BrowserIdentity.swift](../../../swift-tailscale/Sources/TailscaleBrowserSupport/BrowserIdentity.swift) serializes only machine, node and network-lock exports in a version-1 JSON value under `swift_tailscale.browser.identity.v1:<control authority and path>:<identity name>`; the default hosted identity adopts the earlier `swift_tailscale.browser.validation.identity.v1` entry once. It restores the existing `NodeState`, which rotates discovery keys. No auth key or discovery secret is stored. This is a browser-specific validation format, not native KeyFile compatibility. The private strings are ordinary localStorage data accessible to same-origin JavaScript; there is no secure erasure, and this storage is not accepted for production use.

The runner uses a temporary browser profile, loads a fresh document/Wasm instance and compares only public identities: all three persistent keys stay stable and discovery changes. It checks the exact stored field names, then injects corrupt data and verifies a redacted error, unchanged stored bytes and unrelated data preservation. Eleven Swift decode/restore checks cover malformed, missing, oversize, wrong-version and invalid-key inputs. The Swift host storage checks additionally cover storage denial, quota failure, bounded values and refusing existing-value overwrite. Failure never silently replaces an identity. The temporary profile is removed when the runner exits; manual page runs keep this namespace until explicitly cleared.

`loadBrowserIdentity` owns a noncopyable `NodeState` across suspension. The live Noise check uses its restored machine private key and repeats successfully in the reloaded document. No borrowed memory view crosses an await. These isolated checks validate identity continuity. The separate hosted checks below also establish registered-node reconnect without an auth key. The reusable node adds an exclusive Web Lock with joined release for simultaneous tabs; key-expiry reauthorization is not supported.

## Hosted tailnet counter validation

The combined build passes actual browser-to-HB verified HTTPS through the hosted control map, authenticated home/peer DERP relays, native WireGuard, routing/filter enforcement and userspace TCP. Two POSTs advance the remote counter, then a fresh document reconnects with the same server node ID and no auth key and advances it again. Shutdown leaves zero browser socket handles.

The `../swift-tailscale-examples/wasm` consumer uses the adapter-package `TailscaleBrowser` product and ElementaryUI. `run-browser.cjs --demo --network` exercises its actual controls: connect, increment, idle for 20 seconds, increment, disconnect, key-free reconnect, then document reload and another key-free reconnect. Four HTTPS calls advance HB from 7 through 10; the node ID stays unchanged and disconnect releases all host handles. Its build still requires the explicit TLS/HTTP2 portability overrides.

The current demo flow passes six exactly-once counter increments across idle, transport recovery, simulated page resume, reconnect and reload, plus real second-tab exclusion and joined lease release, on Linux and in Safari 27.2 on macOS 27.2. The four-request run above is the original, shorter counter flow.

Two details matter for live runs. Established idle streams have no fixture read deadline (a 15-second deadline is unsuitable for them). A read-only streaming map request does not publish Hostinfo.PreferredDERP, so the browser sends a separate nonstreaming OmitPeers announcement, matching native ControlLifecycle.sendUpdate and Go v1.104.5 MapRequest semantics at capability >= 68. Native HB then observes the browser online with home DERP region 1; its observer waits a bounded time for asynchronous log delivery.

The original counter milestone supported one exact `.ts.net` peer, relay-only IPv4 and serial, bounded HTTPS requests on port 443. A peer identity/address/relay change ends the connection scope. The [reusable-node design](../../Sources/TailscaleBrowser/TailscaleBrowser.docc/BrowserNodeLifecycle.md) covers expanded streaming, multi-peer IPv6, recovery and tab ownership. Direct outer UDP is unavailable, and browser identity storage is not accepted for production use.

For a private live run, set `SWIFT_TAILSCALE_BROWSER_TAILNET_AUTH_FILE` to an auth-key file and `SWIFT_TAILSCALE_BROWSER_TAILNET_DNS` to the exact target hostname. Neither contents nor private identity enter printed results. The runner serves credentials only from its loopback origin with `Cache-Control: no-store`; reload supplies an empty key. A live diagnostic retry can preserve its identity using `SWIFT_TAILSCALE_BROWSER_PROFILE_DIRECTORY` and a fixed nonzero `SWIFT_TAILSCALE_BROWSER_PORT`. That directory contains private browser state and is kept after the run. `SWIFT_TAILSCALE_BROWSER_TAILNET_RECONNECT=1` with that retained profile supplies no key even on the initial page and needs no auth-key file. Keep the original origin/port; localStorage identities are origin-scoped. The normal regression run still creates and deletes a fresh temporary profile.

## Validation cadence

The node API adds production streaming, concurrent IPv4/IPv6, admission and lifecycle coverage. Portable code also builds natively, but that does not make browser failure coverage redundant. Run the checks a change affects:

| Check | When it is needed |
| --- | --- |
| Host, identity and lifecycle Node tests | Changes to the JS adapters or their Swift contracts; fast deterministic bounds, timeout, ownership, cancellation and storage failures |
| Combined browser Swift suite (Chromium and Firefox) | Browser/portable protocol, dependency, binding, buffer or lifecycle changes; includes the four TLS-engine groups and end-to-end TCP/HTTPS fixture |
| Actual demo UI with `--demo --network` | Consumer packaging, public browser API or application lifecycle changes; checks idle, disconnect, key-free reconnect/reload and zero handles |
| Disposable Headscale | Registration, incremental maps, auth rejection or control transport changes |
| Official NIO portability review | NIOHTTP2/NIOSSL dependency updates; validate a candidate with this combined suite before removing forks |
| 32-bit checksum oracle | Wire checksum, arithmetic or relevant compiler changes; keep the independent 204-case oracle even though HTTPS also exercises checksums |
| BridgeJS failure reproducers | Generator/compiler changes or removal of the associated workaround |
| WasmNetworking Node socket probe / Embedded checks | Their own Node host, SDK or Embedded boundaries; Node TCP/UDP is not a browser capability and Embedded is not this hosted Wasm runtime |

Root build, full debug and strict lint are the code-change checks. Release, sanitizers, native interop and benchmarks follow affected native consumers; a browser harness or documentation edit does not need the full native matrix. HTTP2/TLS provider assertions live in the combined suite.

The runner records the engine version, startup time, memory and all timing samples. The [Safari handoff](SAFARI-HANDOFF.md) runs the same assertions through actual macOS Safari; the protocol suite and the live demo pass in Safari 27.2 on macOS 27.2.

## Consumer provider configuration

This validation consumer uses the same Apple SwiftNIO revision and NIOSSL fork revision as the browser demo. Its checked-in `.swiftpm/configuration/mirrors.json` redirects the official NIOSSL URL to the fork. HTTP2 and TLS coverage are always compiled; no local-source environment variables, snapshot preparation or `swift package edit` steps are required. Keep the mirror file and lockfile when checking out this package. See the [consumer setup guide](../../Sources/TailscaleBrowser/TailscaleBrowser.docc/BrowserProviderSetup.md).

Retire the forks only after official releases build for WASI and a candidate passes this combined suite and the demo; the [consumer setup guide](../../Sources/TailscaleBrowser/TailscaleBrowser.docc/BrowserProviderSetup.md#return-to-upstream-releases) describes the migration. Native library dependencies remain official releases.

## Active checks

- `runBrowserChannelChecks` covers six groups of channel/loop contracts: FIFO jobs, injected deadlines/cancellation, flush gating and owned bytes, transport completion and writability, reentry and deferred close cleanup, bounded writes and shutdown. Completion tokens belong to one channel; closed option access fails. The checked-Sendable channel uses short `Mutex` sections and invokes NIO callbacks outside locks. It supports only the ordinary single-thread WASI runtime, never blocks on futures and rejects unsupported half-close operations.
- `runBrowserEarlyPolicyChecks` uses the exact native framing and JSON/key parser: incomplete prefixes remain buffered, ordinary HTTP/2 bytes survive, oversized early payloads fail, Go-compatible optional challenges pass and malformed/type-invalid challenges fail.
- `runBrowserSwiftTransportChecks` retains 21 scenarios covering partial/coalesced reads, EOF, binary-only input, concurrent-operation rejection, receive byte/chunk limits, abort, owned writes, backpressure, negotiated protocol, HTTP status/UTF-8/body limits and injected open/read/write/Fetch deadlines. Cleanup checks require zero socket handles and timers, including cancellation of individual Swift tasks, all pending host operations and reuse afterwards.
- `runBrowserSwiftHostChecks` covers synchronous/deferred callbacks, thrown browser errors and healthy calls afterward, eleven storage assertions, and cancellation/expiration with zero retained browser timers. `runBrowserSwiftLeaseChecks` covers duplicate ownership, lifecycle notifications without unlocking, listener removal, unsupported hosts, a delayed release barrier and actual browser Web Locks. `runBrowserIdentityStorageChecks` covers the pluggable identity storage in nine groups: the memory and localStorage storage contracts, the provider's size and no-overwrite bounds around a custom storage, redacted storage errors, and page-local Web Lock scoping against a lock held by another owner.
- `runBrowserEcho` tests 1, 257 and 65,536 bytes through actual Chromium WebSockets through the byte channel and browser socket driver. The fixture XORs every byte and splits responses into 251-byte messages; Swift reads at most 137 bytes and verifies all 65,794 bytes. The fixture independently checks the byte total.
- `runBrowserCrypto` runs six scenarios: RFC7748 X25519 agreement; all seven Go low-order encodings and their high-bit variants under strict and NaCl policies; RFC8439 AEAD bytes; rejected-tag failure atomicity at ten buffer sizes (0–65,536); random identity generation/export/restore with stable machine/node/network-lock keys and rotated discovery keys; and caller-owned export mutation. The native rawRepresentation provider bug remains independent.
- Optional `runBrowserProbe` fetches and decodes the public control key, validates a complete DERP greeting through reads of at most seven bytes and observes the expected control WebSocket rejection without a Noise handshake. These are unauthenticated bootstrap checks, not a working tailnet connection.
- Optional `runBrowserNoise` uses the restored machine key, the existing `ControlNoiseHandshake` and the official WebSocket handshake query. It reads the 51-byte response through bounded reads and authenticates the responder, deriving a redacted session. It then uses the actual directional record codecs to send an encrypted HTTP/2 preface/empty SETTINGS and authenticate a server record. This does not parse the early challenge or open an HTTP/2 stream; the early-policy and HTTP/2 checks cover those separately. It sends no registration or map request.
- Optional `runBrowserDERP` uses production `ClientHandshake` to authenticate two fresh relay identities. It sends 1-, 257- and 1,200-byte fixture packets in each direction through production `PacketCodec` and checks source identity and every payload byte (six packets / 2,916 bytes). Partial trailing frames survive handshake completion; incoming Pings are answered on that socket. These payloads are not WireGuard or tailnet traffic. Final handle count must be zero.
- With the pinned HTTP/2 provider, `runBrowserHTTP2` composes the actual native Noise/early-JSON handler and NIOHTTP2/HPACK. A harmless GET `/` completes with HTTP 302 over the encrypted control stream. The runner requires the same status in a new document using the restored machine identity. It does not follow the redirect, enroll a node or request a map.

The host adapter owns bounded byte queues (1 MiB / 1,024 chunks), copies writes before suspension and observes `bufferedAmount` with a 128 KiB high-water limit. An injected clock controls bounded setup and fixture deadlines; established control/relay reads stay pending until data, EOF or owner release. Swift releases each handle in `defer`; release is idempotent and rejects pending operations. Hosted reconnect and document reload pass; lifecycle checks use synthetic page events, not physical sleep/wake or a real network change. Browser WebSocket provides no TCP-style write-half close.

## Run

From this package's root, with the official SDK installed in `../swift-tailscale/.build/embedded-sdk` (`make wasm-sdk` installs it), use Swift 6.4.3, Node/npm and Chromium (or Firefox through Playwright). Run one validation command at a time. Keep this regression scratch directory separate from the demo workspace so each consumer owns its resolution state. Keep the checked-in Swift/npm lockfiles and the NIOSSL mirror. Unset `JAVASCRIPTKIT_EXPERIMENTAL_EMBEDDED_WASM`; this package targets ordinary Wasm.

```sh
python3 Validation/WasmBrowser/prepare-core-links.py   # or --core /path/to/swift-tailscale
swift package --package-path Validation/WasmBrowser \
  --scratch-path "$PWD/.build/wasm-browser/build" \
  --swift-sdks-path "$PWD/../swift-tailscale/.build/embedded-sdk" --swift-sdk swift-6.4.3-RELEASE_wasm \
  --disable-experimental-prebuilts -Xcxx -fno-exceptions \
  js -c release --no-optimize --default-platform browser \
  --output "$PWD/.build/wasm-browser/Package"
cp Validation/WasmBrowser/package-lock.json .build/wasm-browser/Package/package-lock.json
npm ci --prefix .build/wasm-browser/Package --ignore-scripts --no-audit --no-fund
env SWIFT_TAILSCALE_EXPECT_TLS=1 node Validation/WasmBrowser/run-browser.cjs
env SWIFT_TAILSCALE_EXPECT_HTTP2=1 SWIFT_TAILSCALE_EXPECT_TLS=1 node Validation/WasmBrowser/run-browser.cjs --network
```

BridgeJSTool needs SwiftSyntax as a regular library, so source-built host tools are required. An initial build can take several minutes. Use the `js` packaging command for browser artifacts: it supplies the static stdlib, reactor linking and entry-point exports required by the browser setup. The native-driver experiment can rebuild host tools on repeated invocations. `CHROMIUM_PATH` selects an installed Chromium executable. The runner serves a loopback origin, uses a temporary browser profile and cleans up its fixture. `--network` contacts the tested public HTTPS/WSS endpoints and sends the small relay fixture described above. It does not enroll a node or use credentials. On hosts where Chromium's OS sandbox is unavailable, such as some containers and VMs, `CHROMIUM_NO_SANDBOX=1` selects an OS-sandbox exception; web security, CORS and certificate validation remain enabled. Supply browser shared libraries through the host environment if needed.

For manual public protocol checks, serve this package's root with `python3 -m http.server 8000 --bind 127.0.0.1` and open `http://127.0.0.1:8000/Validation/WasmBrowser/browser.html?network=1`. The `echo` query requires the runner's WebSocket fixture.

To measure the outbound relay peer lookup locally, open the same page with `?peerBenchmark`. For 8 and 512 peers it runs one warm-up and five samples. Each sample checks the returned peer IDs across 4,096 lookups and across 128 directory rebuilds with one lookup each. The two durations are reported in that order. Use `?peerPackets` for the matched 192 KiB HTTPS transfer through two userspace stacks. It counts encrypted relay packets after a key lookup in each direction and alternates the pre-index lookup and the production index in the same browser.

## Disposable Headscale enrollment fixture

The combined graph also contains `runBrowserEnrollment`. It uses the native registration request/authorization policy, uncompressed length-prefixed map decoder and `NetmapState`. Three ordinary-browser model groups retain native test inputs for registration defaults/rejection, every map-frame split and malformed length/JSON/truncation, and snapshot/peer patch/removal semantics.

`run-headscale.py` is a fixture hook for the existing pinned `interop-control-map.sh`; it does not build Swift. Build/package the optional HTTP2 graph described below first, install its npm lockfile, then run:

```sh
env SWIFT_TAILSCALE_FIXTURE_RUNNER="$PWD/Validation/WasmBrowser/run-headscale.py" \
  SWIFT_TAILSCALE_CORE_API_RELAY_PORT=1 ../swift-tailscale/scripts/interop/interop-control-map.sh
```

Supply the same Chromium path/shared-library environment as the ordinary runner. Docker (or `SWIFT_TAILSCALE_HEADSCALE_BINARY`) and OpenSSL are prerequisites. The script reuses the reviewed Headscale pin and its exact image digest; no real-tailnet credentials are used. Port 1 is only a dummy advertised relay for this control fixture; no DERP traffic is attempted.

The harness checks invalid-key rejection, enrollment, assigned addresses and relay metadata, a live peer arrival from an isolated second browser context, and registration/map retrieval after document reload with no auth key supplied. The external Headscale node listing must contain two identities, with the original node ID present exactly once. Auth keys stay in memory/private fixture files and must be absent from localStorage. Diagnostics report fixed stage names, never credential-bearing request/response bodies. The existing fixture trap removes enrollment keys, private TLS keys and server state.

`headscale-proxy.cjs` serves only the loopback harness. It forwards public-key Fetch and the official WebSocket control path to Headscale HTTPS using the fixture CA and hostname verification. Browser TLS/CORS checks remain enabled; the same-origin loopback proxy avoids a global test-CA installation. The public control GET check separately exercises direct browser WSS. This proxy is test infrastructure, not a required production gateway.

The control driver reads one primary response at a time, the map stream once it opens, plus one auxiliary request answered beside it: the relay announcement (P6), which the enrollment check sends on a second stream to Headscale before reading the peer arrival on the original one. Requests are at most 16 KiB. Registration responses remain bounded to 1 MiB total; continuous map collection bounds unread bytes instead of the lifetime stream total. Consuming DATA returns both connection and open-stream receive credit, including padding, and the driver flushes that credit before waiting for more input. An actual NIOHTTP2 regression fills the initial 65,535-byte window and delivers an exact 2 MiB stream after repeated consumption. A raw padded END_STREAM case checks that padding is credited and only connection credit is returned after closure. These additional browser limits do not change the native decoder's 256 MiB cap. The enrollment fixture still stops after its required map event. This fixture does not cover the session owner's lifecycle and retries or registered-peer traffic.

## WireGuard and userspace TCP

`runBrowserWireGuard` ports the native one-peer endpoint exchange to the browser SDK. Two actual tunnel endpoints authenticate, then exchange payloads of 1, 257 and 1,200 bytes in both directions. The live run carries both handshake and ciphertext through authenticated public DERP WebSockets and checks the exact ciphertext and decrypted payload. Replayed packets are rejected. A corrupted authentication tag is tested before the valid packet, which must still succeed.

`runBrowserTCP` runs two actual native userspace IP/TCP stacks in a structured task group. Their packets cross two WireGuard endpoints entirely inside Wasm; no browser socket carries plaintext HTTP. It verifies the exact `/api/count` request and HTTP 200 JSON response, seven-/thirteen-byte application reads, write-half close, EOF, timeout and joined shutdown. The diagnostic requires packets delivered in both directions (2 and 3 in the observed run) rather than a fixed minimum, because TCP packet coalescing varies the count. This is separate from the public DERP check and registered Headscale node checks; it does not establish a registered remote counter connection or HTTPS.

The browser packet engine also compiles the unchanged native dataplane, routing, source-ownership enforcement and packet filter. The TCP HTTP check also passes through this runtime assembly in Chromium, using native route lookup, source ownership and the installed TCP filter rules. These checks establish correctness only; no throughput, allocation, binary-size or Swift/Rust comparison is claimed.

## HTTP/2 and TLS regression coverage

The combined suite retains the socket-free HTTP2/HPACK GET/204 exchange over seven-byte fragments in [BrowserHTTP2EngineChecks.swift](Sources/WasmBrowser/HTTP2/BrowserHTTP2EngineChecks.swift), including stream IDs, headers, END_STREAM and write completion. It runs through `runBrowserControlFlow` alongside the existing receive-flow-control checks. The network run additionally exercises actual Noise/control HTTP2 and reload.

[TLS engine checks](Sources/WasmBrowser/TLS/BrowserTLSChecks.swift) and their [certificate fixture](Sources/WasmBrowser/TLS/TLSFixture.swift) live directly in this package. They retain the verified handshake, ALPN, exact bidirectional bytes, fragmented records, wrong-host rejection and empty-trust-store rejection. The combined TCP/HTTPS and streaming fixtures remain enabled.

The retired standalone probes demonstrated that official HTTP2 1.46.0 pulled NIOPosix into WASI, and SSL 2.37.6 failed on socket BIO/libc facilities. NIO's `EmbeddedChannel` also called a blocking `wait()` forbidden on WASI; its async testing channel required unavailable Dispatch. These findings explain the portable browser channel and consumer forks. This combined suite carries the runtime checks for any future upstream candidate.

### Existing hosted-counter trust anchors

The production [BrowserPublicTrust.swift](../../../swift-tailscale/Sources/TailscaleBrowserSupport/TLS/BrowserPublicTrust.swift) contains public ISRG Root X1 and Root X2 PEM certificates for the Let's Encrypt demo endpoint. This is an explicit, limited root set, not a general browser WebPKI bundle. NIOSSL verifies the chain, validity dates and exact hostname; outer Fetch/WSS connections use the browser's trust store independently. The source certificates are ISRG's [Root X1](https://letsencrypt.org/certs/isrgrootx1.pem) and [Root X2](https://letsencrypt.org/certs/isrg-root-x2.pem). DER SHA-256 fingerprints:

- X1: `96BCEC06264976F37460779ACF28C5A7CFE8A3C0AAE11A8FFCEE05C0BDDF08C6`, expires 2035-06-04.
- X2: `69729B8E15A86EFC177A57AFB7171DFC64ADD28C2FCA8CF1507E34453CCB1470`, expires 2040-09-17.

The separate local TLS fixture uses its own public test certificate/key, valid November 2026 through November 2046.

## Retained provider findings

BridgeJS-generated pointer/Unmanaged glue emits strict-memory-safety warnings. No authored unsafe shim or diagnostic suppression is added. The independent [synchronous-exception reproducer](../WasmNetworking/README.md#known-failure) still fails.

A direct async typed-array write fails complete concurrency checking in generated `_bjs_awaitPromise` code: `sending value of non-Sendable type '(Int32, Int32) -> Void' risks causing data races`. To reproduce, copy [AsyncTypedArrayWrite.swift](known-failures/AsyncTypedArrayWrite.swift) into `Sources/WasmBrowser/`, repeat the Wasm build, then remove the copy. The working write path imports a Promise synchronously and awaits `JSPromise.value()` with actor isolation preserved. Operational errors are Promise rejections. This bounds the working path without closing the generator defect. `JavaScriptEventLoop` must be imported explicitly for the isolated Promise API.

See the [browser transports article](../../Sources/TailscaleBrowser/TailscaleBrowser.docc/BrowserTransports.md) for protocol references and the [provider setup guide](../../Sources/TailscaleBrowser/TailscaleBrowser.docc/BrowserProviderSetup.md) for the provider forks. Embedded has independent compiler, crypto and runtime blockers. These checks make no throughput, allocation, full-client size or Swift/Rust performance claim.
