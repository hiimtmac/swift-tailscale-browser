# Getting started in the browser

Build a Swift/Wasm page that enrolls a browser node, connects to a tailnet peer over HTTPS and handles the errors an application can act on.

## Overview

A browser page cannot open UDP sockets or raw TCP connections. It can make HTTPS requests and open WebSockets. `TailscaleBrowser` runs the node's protocol stack in Swift inside the page: the Noise-encrypted control session, WireGuard encryption, packet filtering and a userspace IP/TCP stack. Control and DERP relay traffic travel over browser WebSockets, so every peer connection is relayed through DERP. The browser never sees plaintext tailnet traffic, and the node is reachable only from the page that runs it, not from other tabs or the operating system.

The product is experimental. It needs the official Swift 6.4 Wasm SDK (ordinary Wasm, not Embedded Swift) and a browser with Web Locks in a secure context.

## Add the dependency

Depend on this package from `swift-tailscale-browser` and use the `TailscaleBrowser` product from a target you build for WASI. The browser providers currently need two reviewed forks configured in **your** application package; follow <doc:BrowserProviderSetup> before resolving.

Your application also packages JavaScriptKit's runtime and a Wasm loader; use JavaScriptKit's `swift package … js` command, since ordinary `swift build` does not produce a servable browser package. `../swift-tailscale-examples/wasm` is a complete consumer with build, packaging and serving commands. The library itself contains no handwritten JavaScript and needs no BridgeJS plugin.

## Connect and make requests

```swift
import TailscaleBrowser

let status = try await BrowserClient.withNode(authKey: authKey) { node in
    let reply = try await node.request(
        to: "hb.example.ts.net", method: .post, path: "/api/count"
    )
    return reply.status
}
```

`BrowserClient.withNode(authKey:configuration:operation:)` acquires the page's identity, enrolls or restores the node, runs your closure once with a `BrowserNode` and joins all workers before returning. The auth key is used only for enrollment and never stored; later calls can pass an empty key. The node reconnects its transports by itself, but it never repeats your closure or a request, so a failed POST may or may not have reached the server; reconcile before retrying.

`BrowserNode` offers:

- `request(to:port:addressFamily:method:path:headers:body:)` for a buffered HTTPS exchange of at most 64 KiB of body each way; the response includes its status, headers (for example `Location`; redirects are not followed) and body;
- `streamResponse(to:…)` for incremental uploads and downloads;
- `withTCPConnection(to:port:addressFamily:operation:)` for a raw TCP stream.

`BrowserClient.withConnection(authKey:peerHostname:configuration:operation:)` is a convenience for an application with one HTTPS peer.

## Configure the node

`BrowserConfiguration` holds the settings:

| Property | Default | Meaning |
| --- | --- | --- |
| `controlURL` | `https://controlplane.tailscale.com` | Control server base URL, optionally with a port and path prefix |
| `trustRoots` | ISRG roots | PEM certificates (1 to 64) trusted for inner HTTPS to peers |
| `identityName` | `default` | Selects one of several saved identities per control server |
| `hostname` | `wasm` | The node's hostname |
| `ephemeral` | `false` | Requests ephemeral registration on sign-in and reconnect |
| `preferredRelayRegion` | `nil` | A DERP region to prefer as home |
| `maximumConnections` | 16 | Active and opening connections |
| `requestTimeout` | 30 s | Setup and response-head deadline; see <doc:BrowserNodeLifecycle#Streaming-and-bounds> |
| `maximumBufferedResponseBytes` | 64 KiB | Limit for buffered `request` responses |

Use `BrowserConfiguration(ephemeral: true)` when enrolling a new identity to request automatic removal after inactivity. The control server decides whether to honor the request and when to remove the node. With the default storage the browser still saves the identity locally and retries dropped connections; use a fresh `identityName` if the current identity is already enrolled. To enroll anew on every page load, keep the identity in memory as described in <doc:#Choose-identity-storage>.

`controlURL` must be HTTPS; plain HTTP is accepted only for `localhost`, `127.0.0.1` or `[::1]` during development. Credentials, queries and fragments are rejected. The page fetches `<url>/key`, so the server must allow the page's origin through CORS, and opens `<url>/ts2021` as a WebSocket. Relays come from the server's DERP map and need browser-trusted WSS certificates. Headscale serves both paths but sends no CORS headers, so a self-hosted deployment needs a reverse proxy that adds them. Invalid settings, including unparsable trust roots, fail with `invalidConfiguration` before any network use.

## Choose identity storage

The node's identity holds its private keys. `withNode`, `withConnection` and `forgetIdentity` take an `identityStorage` argument that decides where it lives:

| Storage | Lifetime | Use |
| --- | --- | --- |
| `.localStorage` (default) | Survives reloads; shared by the origin's tabs | A browser that should stay the same node |
| `MemoryBrowserIdentityStorage()` | This page only; nothing is written to browser storage | A fresh node on every page load |
| Your own `BrowserIdentityStorage` | Your choice | For example `sessionStorage`, or keys wrapped with WebCrypto |

```swift
let storage = MemoryBrowserIdentityStorage()
let configuration = BrowserConfiguration(ephemeral: true)
try await BrowserClient.withNode(configuration: configuration, identityStorage: storage) { node in
    // ...
}
```

Pair memory storage with `ephemeral: true` so control removes the abandoned node after the page closes. In-page reconnects keep the identity, and a reload enrolls a new node. Pass the same instance to `forgetIdentity`; a different instance holds no identities.

A custom storage implements `isSharedAcrossPages`, `read(scope:)`, `create(scope:value:)` and `remove(scope:)` on the main actor:

- `read` returns `nil` when nothing is stored; `create` must fail rather than overwrite; `remove` succeeds when nothing is stored.
- The value is opaque text of at most 4096 UTF-16 code units. Core generates and parses it; authorization keys never reach storage. The library checks sizes in both directions and refuses to create over an existing identity, so a faulty storage cannot replace keys or feed core oversized input.
- Errors surface as `connectionFailed` without the value or the underlying error.
- Return `true` from `isSharedAcrossPages` when other tabs of the origin see the same identities. The library then holds a Web Lock per identity so only one document runs it. Page-local storage gets a lock scoped to the page, so other tabs never wait for it; each page still runs at most one node.
- The methods are synchronous because core calls them synchronously; asynchronous stores such as IndexedDB need a synchronous cache in front of them.

## Handle setup errors

| Error | What to do |
| --- | --- |
| `needsLogin(url:)` | Open the approved login URL, then connect again with the same identity. Hosted Tailscale control accepts HTTPS links to `tailscale.com` and its subdomains. Custom control accepts HTTPS links, and plain-HTTP loopback control can also return HTTP links. |
| `authenticationRejected` | Check the auth key and node approval in the control server. This error also covers a control-provided login URL that failed the policy above. |
| `controlUnreachable` | Fetch, WebSocket or Noise setup with the control server failed |
| `identityInUse` | Another tab or document of this origin runs the node, or this page already runs a node or is removing an identity: one node per page at a time |
| `connectionFailed` | Another setup failure, such as an unusable relay map or identity storage |
| `responseTooLarge` | The tailnet's map outgrew the browser's 1 MiB buffer while the node ran; reconnecting would download it again, so the node's scope ends. At connect time the same condition reports `connectionFailed` |

Errors never contain credentials, persisted keys or response bodies.

## Forget an identity

`BrowserClient.forgetIdentity(configuration:)` deletes the saved node for one control server and identity name, so the next connection enrolls a new node. It fails with `identityInUse` while a document runs that node.
