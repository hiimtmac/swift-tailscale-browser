# ``TailscaleBrowser``

Run a relay-only Tailscale node inside a browser page with ordinary Swift on WebAssembly, and make TCP and HTTPS connections to tailnet peers.

## Overview

`TailscaleBrowser` compiles only for WASI in its separate adapter package, so it is not part of host documentation builds.

## Topics

### Essentials

- <doc:BrowserGettingStarted>
- <doc:BrowserProviderSetup>

### Identity storage

- ``BrowserIdentityStorage``
- ``LocalStorageBrowserIdentityStorage``
- ``MemoryBrowserIdentityStorage``

### Behavior

- <doc:BrowserNodeLifecycle>
- <doc:BrowserTransports>
