# Official Swift SDK / JavaScriptKit networking probe

This isolated development package investigates a JavaScript-hosted transport boundary. It does not depend on the root package or add a production dependency. The official Swift 6.4.1 Wasm SDK is retained; Node supplies TCP and UDP through `node:net` and `node:dgram`. Browser JavaScript does not expose those raw sockets.

JavaScriptKit 0.65.0 is exactly pinned, with SwiftSyntax 604.0.0, the release native builds use. The root package's dependency graph is unchanged. JavaScriptKit is MIT licensed, SwiftSyntax uses Apache-2.0 with the Swift Runtime Library Exception, and the WASI shim is MIT OR Apache-2.0. Unchanged dependency checkouts/npm packages retain their notices; no upstream sources are vendored here. Project Swift code retains Swift 6, complete concurrency checking, strict memory safety and Lifetimes. External targets use their unchanged upstream settings. BridgeJS additionally requires its `Extern` experimental feature and plugin.

`Probe.swift` exports one asynchronous entry point through `@JS` and imports host functions through `@JSFunction`. A host Promise represents a pending I/O operation. `JSPromise.value()` suspends Swift while preserving actor isolation. `JSUint8Array` supplies owned binary storage; the host copies outgoing payloads before an asynchronous write retains them. No Wasm pointer crosses an await. The byte-by-byte verification deliberately favors safety and clarity over speed. The release also implements direct async imports: the probe checks one simple return plus synchronous JS throws and Promise rejections through that path.

The loopback fixture checks TCP binary traffic at 0, 1, 255, 4,096 and 65,536 bytes, bounded partial reads, write-half shutdown followed by a response and EOF, UDP message boundaries at 0, 1, 64, 1,200 and 4,096 bytes, connection refusal, async exception bridging, rejected Promises, explicit abort of a pending UDP receive, and a direct BridgeJS async import. It checks host handle cleanup and byte/message totals independently of Swift's assertions.

This is an integration experiment, not a general socket library. The host allows one pending read per handle and bounds its UDP queue at 16 messages. Resource ownership uses explicitly closed host handles. A future adapter needs a noncopyable Swift owner, automatic task-cancellation propagation, complete write/read backpressure and shutdown behavior, deadlines, peer metadata, DNS, TLS/trust verification and network-change integration. It also needs actual Control/DERP/TunnelIO consumers and performance measurements. Explicit host abort in this probe does not establish Swift Task cancellation support.

The matching Rust client uses native asynchronous socket transports; this probe only investigates supplying equivalent host capabilities to Swift Wasm. It does not port Rust structure or change either implementation's wire behavior. No Swift/Rust performance or full-client size claim follows from this workload.

On Linux arm64 Swift 6.4.1 / Node 18.19.1, ordinary Wasm passes **16 scenarios**, 69,888 TCP bytes, five UDP datagrams and handle cleanup. Embedded Swift builds are not supported. BridgeJS-generated closure code emits strict-memory-safety warnings; the flag is kept enabled and warnings are not suppressed. Both must be resolved before this boundary is used in production.

## Running

From the `swift-tailscale-browser` package root, with Node and npm installed:

```sh
make test-wasm-networking
```

`make wasm-sdk` (run automatically) installs the official Swift Wasm SDK into the core checkout's `.build/embedded-sdk`; set `WASM_SDKS` to use another directory containing the same artifact bundle. The build output goes to `.build/wasm-browser/networking`. The target uses the tracked npm lock for the generated package's exact WASI shim, disables npm lifecycle scripts and does not invoke `wasm-opt`. The first build compiles the bridge generator and SwiftSyntax from the resolved source pins. No global SDK or npm install is needed.

## Known failure

A separate synchronous-import error path fails in ordinary release execution. After `make test-wasm-networking`, run its reproducer (currently fails):

```sh
node Validation/WasmNetworking/run.mjs .build/wasm-browser/networking --exception-regression
```

Node reports an unhandled rejection; diagnostic observation also caught a stale reference in the next imported call. The cause is unknown. The passing async error path does not fix this regression.
