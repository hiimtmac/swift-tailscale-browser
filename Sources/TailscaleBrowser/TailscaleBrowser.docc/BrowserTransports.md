# Browser transports and host adapters

How control and relay traffic reach the network through browser WebSockets, and how the Swift host adapters own sockets, timers and buffers.

## Overview

A native node talks to control over an HTTP upgrade on its own TCP socket, to DERP over another upgraded socket, and to peers over UDP. A page has none of those: it has `fetch`, `WebSocket` and timers. `TailscaleBrowser` keeps every protocol and cryptographic layer in Swift and swaps only the outer transports:

| Native boundary | Browser replacement |
| --- | --- |
| Control key fetch over native HTTP/TLS | Browser `fetch` with ordinary certificate and CORS enforcement |
| Control socket and HTTP upgrade | Browser WebSocket; Noise and HTTP/2 run unchanged over its byte stream |
| DERP HTTP transport | Binary WebSocket byte stream; DERP framing, authentication and ping behavior unchanged |
| Direct UDP, STUN and endpoint discovery | Omitted; the node is relay-only and never advertises direct reachability |
| Host DNS and outer TLS | The browser resolves and authenticates the WSS host; tailnet names come from the network map |
| Native route and interface monitor | `online`, `pagehide` and `pageshow` events |

Relay-only refers to the *outer* network. Inside the encrypted tunnel the node still runs its userspace IP stack.

## The browser protocol

The wire behavior follows Tailscale Go's own browser client (`cmd/tsconnect`), which is the reference for this target:

- **Control** connects to `<control URL>/ts2021` with WebSocket subprotocol `tailscale-control-protocol`. Browser WebSocket constructors cannot set arbitrary headers, so the initial Noise handshake message is base64 encoded in the `X-Tailscale-Handshake` query parameter. The server accepts the WebSocket, then processes the handshake; it permits cross-origin WebSockets.
- **DERP** connects to `wss://<host>[:port]/derp` with subprotocol `derp` using binary messages. A custom DERP deployment must enable WebSocket support (Go's `AddWebSocketSupport`).
- Both are byte streams: message boundaries carry no meaning, so a five-byte DERP frame header can span messages. Only binary messages are accepted.

Headscale v0.29.7 serves both paths (GET and POST `/ts2021` delegate to Tailscale's `controlhttpserver.AcceptHTTP`, and its embedded DERP accepts the `derp` subprotocol), but other control servers, DERP deployments and reverse proxies need their own compatibility checks.

## Reference behavior

Go (Tailscale v1.104.5, `73a48057aaf5f60e4f770b398e9b7af576b01dbe`) defines the browser transport above, and this target follows it. tailscale-rs has no browser transport: its DERP client splits a native `AsyncRead + AsyncWrite` HTTP-upgrade socket into framed halves. Swift reuses its own native DERP, Noise and WireGuard state machines unchanged over the WebSocket byte stream, so no protocol behavior differs from the native node. Two browser-only policies differ by design: reconnect backoff (**BR1**, see <doc:BrowserNodeLifecycle#Reference-behavior>) and the browser identity storage format (see <doc:BrowserNodeLifecycle#Identities>).

## Host adapters

The host adapters are Swift code over JavaScriptKit's ordinary runtime API; the library has no handwritten JavaScript, no BridgeJS imports and no build plugin. This adapter package builds only for Wasm, while portable policy code in core (directory, routing, configuration, retry timing) also builds natively so it can be tested there.

- **WebSockets.** Incoming binary messages become a byte stream bounded by bytes and chunk count. Outgoing views are copied before any suspension, and writes wait while the socket's `bufferedAmount` is high. Each member read from JavaScript is type-checked: a non-`ArrayBuffer` message, a close event without a numeric code and string reason, or a missing `bufferedAmount` fails the transport with an explicit error. Host calls that can throw use JavaScriptKit's throwing calls, and event listeners are removed through the exact handle that registered them.
- **Ownership.** Socket callbacks update actor-owned state synchronously; they do not spawn a task per event. Structured task groups join deadlines and cancellation, and a watchdog stops host I/O before its group joins, because cancelling a Swift task cannot interrupt a JavaScript promise. Handles are released idempotently, failing outstanding operations.
- **Liveness.** An exchange read or write fails after 15 seconds without progress. An idle read — the control map long-poll after its first snapshot, or a DERP connection after setup — waits for the server's next keepalive, so it fails after 120 seconds instead, the native node's control map watchdog (CL2) and DERP receive timeout (D15). Without that deadline, a half-open WebSocket that fired no `close`, `error`, `online` or `pageshow` event would leave a stale netmap and a dead relay. The failure takes the ordinary reconnect path (BR1).
- **Timers.** `BrowserClock` clears its host timer when a wait completes or is cancelled. The standard executor's delayed jobs expose no timer handle, so a cancelled `Task.sleep` could leave a host timer queued.
- **Copies.** Bytes copied from JavaScript go through a safe indexed loop; JavaScriptKit 0.65 has no safe bulk copy. Only Swift-owned arrays cross a suspension; no borrowed Wasm memory does.

## NIO without sockets

The control session's HTTP/2 and the inner TLS use NIOCore, NIOHTTP2 and NIOSSL, but not NIOPosix. A socket-free channel carries owned `ByteBuffer`s with bounded queued and in-flight bytes and write counts, and completes a write promise only after the transport's asynchronous send. A completion token names its channel, so another channel cannot acknowledge its write. A single-thread event loop runs jobs in FIFO order at equal deadlines on an injected clock, runs callbacks outside its state lock, and drains a bounded number of jobs per pass. It rejects native and multithreaded runtimes.

## Code layout

The browser target depends on the portable `Control`, `DERP`, `Dataplane` and `Transport` targets. Native sockets, file-system work, network monitoring and runtime orchestration live in the corresponding `…Native` targets, which the browser never imports. There is no separate browser host target.

## Smaller downloads

A release build packaged with `--no-optimize` keeps DWARF and the Wasm name section. Stripping them with `llvm-objcopy --strip-debug --remove-section=name` leaves every non-custom section, including code, data, imports and exports, byte-identical. Serve the stripped module with `Content-Encoding: br` or `gzip` to reduce transfer size further; the browser still decompresses the full module. Keep the unstripped artifact for debugging. `../swift-tailscale-examples/wasm/README.md` shows the commands.
