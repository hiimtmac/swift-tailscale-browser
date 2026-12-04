# Browser node ownership and recovery

How a browser node chooses peers and relays, recovers its transports, bounds streams and shares its identity across tabs and page lifecycle events.

## Overview

`BrowserClient.withNode` acquires a Web Lock for the identity scope before it loads the stored identity. One node then owns the authenticated control stream, the current network map, a userspace TCP stack and its supervised relay connections. Your closure runs once. Transport loss restarts transport workers; it never repeats the closure or an HTTP request.

## Node and connection ownership

The peer directory resolves exact names and addresses from the authenticated network map, never host DNS. It rejects ambiguous names and expired or jailed peers and, for duplicate public keys, follows the dataplane's deterministic first claimant. With `BrowserAddressFamily.automatic`, IPv4 is preferred when a peer has both families. Raw TCP accepts IP literals; HTTPS takes a DNS name for certificate verification plus a separate address-family preference.

A connection pins its peer key and its source and destination addresses. Unrelated map updates and relay changes leave it alone; a revoked key or address closes it.

### Relays

The home relay is the first eligible DERP region. A region is eligible when it is not marked no-home and has at least one usable server. Candidates are ordered with `preferredRelayRegion` first, then regions not marked *avoid* before avoided ones, each in ascending region ID order. This is deterministic failover, not a latency measurement. STUN-only, test-only insecure and certificate-name-mismatched relay servers are excluded, because browser WSS authenticates the URL's host and cannot apply native IP overrides.

After five consecutive failures while online, a home region loses home eligibility and the next candidate becomes home; the old region keeps retrying with backoff for peers that still use it. A fresh map restores eligibility, and removing a region from the map withdraws its connection. A relay worker cannot publish after its map revision changes. Non-home relays stay open while connections need them, then keep a ten-second grace after the last peer activity for remaining FIN and ACK traffic. An idle relay can be evicted early to admit a connection within the relay budget.

### Reconnecting

Control and relay workers reconnect with exponential backoff:

- the first retry is immediate, then 250 ms doubling to a 30-second cap, with ±20% jitter;
- a connection that stayed up for ten seconds restarts the sequence;
- while `navigator.onLine` is false the workers wait for the `online` event, rechecking every 30 seconds, and `online` or page-lifecycle recovery ends a pending delay.

Transport failures never end the node. Only an authorization answer does: `authenticationRejected` or `needsLogin(url:)` from re-registration ends the reconnect loop. The node may need approval, a replacement key, or a login URL that passes the browser's control-server policy. Control recovery reuses the saved identity without the enrollment key. Withdrawing a relay advances its generation, so intentional shutdown does not consume the next worker's retry budget.

### Reference behavior

Reference difference **BR1** (browser reconnect backoff). tailscale-rs uses Kameo actor supervision: five immediate restarts, then the owner fails. The browser node used that policy at first. Offline, a browser fails each attempt at once, so a two-second outage ended the node. The browser therefore uses the backoff above and never ends the node for transport failures. Go's browser client was not compared for this decision. Scope: `TailscaleBrowser` control and relay workers only. The native node differs on both: its control connection now retries with Go's `util/backoff` schedule (squared growth from 10 ms to a 30-second cap with 0.5–1.5 jitter, reset after a delivered network map), and its DERP regions keep the five-immediate-restart budget of the approved D7 recovery. The policy is in `BrowserReconnectBackoff` and is covered by the native `Tests/TailscaleBrowserTests` retry-boundary tests and the browser offline outage check.

## Streaming and bounds

`withTCPConnection` lends a noncopyable `BrowserTCPConnection` to one operation. Its `sender` and `receiver` can be used from joined child tasks, one read and one write at a time; a second concurrent reader or writer is rejected. Closing the owner invalidates both, and cancellation or map revocation releases the netstack socket exactly once.

`streamResponse` decodes HTTPS incrementally. `receiveHead` sees the status and headers and `receive` gets owned chunks of at most 64 KiB; awaiting the callback applies backpressure. Upload chunks have the same bound, and `bodyLength: nil` selects chunked upload. Upload and response reading run together, so an early final response cancels and joins a blocked producer. There are no implicit redirects or retries. Both `request` and `streamResponse` take `headers:` (for example `Authorization` or `Content-Type`): names must be tokens and values single-line, at most 100 fields and about 16 KiB; the client sets `Host`, `Connection` and the body framing itself and rejects those and the other connection-specific fields with `invalidRequest`. Certificate and hostname verification stay enabled with in-memory trust roots.

Deadlines differ by API:

- For `streamResponse`, `requestTimeout` bounds connection setup, the wait for the response head and each wait for further network progress. Time inside your `receiveHead`, `receive` and `nextBodyChunk` callbacks pauses it, so event streams and long downloads continue while data arrives.
- The buffered `request` keeps a total deadline, because its response size is bounded by `maximumBufferedResponseBytes`.

Each connection uses fixed 16 KiB TCP rings and the native orphan policy for abandoned sockets (eight retries, 60 seconds in FIN_WAIT_2). Admission limits and per-buffer bounds limit growth; they are not a strict total-memory ceiling across every protocol and stack queue.

## Identities

With the default storage, identities are stored in `localStorage` under `swift_tailscale.browser.identity.v1:<authority><path>:<name>` and locked with the Web Lock `swift_tailscale.browser.identity.owner.v1:` plus the same scope, so each control server and `identityName` has its own node and owner. Only the machine, node and network-lock keys are stored; discovery keys rotate on every restore, and the auth key is never stored. The default hosted identity adopts the earlier unscoped `swift_tailscale.browser.validation.identity.v1` entry once and removes it. The format is a bounded, versioned browser format, not the native key file. Corrupt data fails with a redacted error and is not overwritten.

The private keys are ordinary `localStorage` data, readable by any script on the same origin and not securely erased. This is not production key storage.

`MemoryBrowserIdentityStorage` keeps identities in the page's memory instead and locks them with the same Web Lock name plus `:page:` and a random per-page suffix. A custom `BrowserIdentityStorage` decides its own format and lifetime; see <doc:BrowserGettingStarted#Choose-identity-storage>.

## Page lifecycle

- Cancelling `withNode` aborts pending Fetch and WebSocket work and joins all Swift workers before the identity lease is released. Release waits for the browser's Web Locks request itself to finish, because resolving only the callback's promise races a following acquisition.
- An `online` event, `pagehide` or a persisted `pageshow` invalidates the old transports. The supervisors reconnect with the saved identity; active operations may fail.
- A second same-origin tab gets `identityInUse` while the first owns the node. Destroying the document releases the Web Lock.
- Browsers may suspend a page entirely; recovery starts when it runs again.

`BrowserNode.reconnect()` restarts the transports after a network transition your application detects; existing streams may fail and their writes are not resubmitted.
