# Setting up browser providers

Pin the reviewed Apple SwiftNIO revision and NIOSSL fork in your application package to build `TailscaleBrowser` for Wasm. NIOHTTP2 resolves from Apple.

SwiftNIO 2.105.3 and later guard the NIOPosix socket transport extensions whose types are unavailable on WASI. This allows NIOHTTP2 to keep its dependency on the NIO umbrella product. [SwiftNIO #3808](https://github.com/apple/swift-nio/pull/3808)

The NIOSSL fork supplies separate BoringSSL and WASI portability changes for inner HTTPS to peers.

Configure the NIOSSL mirror in the **consuming application's package**. The adapter declares its dependencies and SwiftPM reads mirrors from the consumer.

## Require the providers

Next to your dependency on this package from `swift-tailscale-browser`, add:

```swift
.package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
.package(
    url: "https://github.com/hiimtmac/swift-nio-ssl.git",
    revision: "a2634efc91f6cf18f31a2c1360ed1534a9384994"
),
```

Your target consumes `TailscaleBrowser`; it does not import NIOHTTP2 or NIOSSL to select these versions. SwiftNIO needs only a minimum release; the NIOSSL fork stays at its exact reviewed revision. The NIOSSL mirror below directs transitive NIOSSL dependencies to the same fork.

## Configure the NIOSSL mirror

If you previously mirrored HTTP2, remove that mapping with `swift package config unset-mirror --original https://github.com/apple/swift-nio-http2.git` and remove the direct HTTP2 fork declaration. If you previously mirrored SwiftNIO, remove that mapping with `swift package config unset-mirror --original https://github.com/apple/swift-nio.git`.

From the directory containing your application's `Package.swift`, before resolving:

```sh
swift package config set-mirror \
  --original https://github.com/apple/swift-nio-ssl.git \
  --mirror https://github.com/hiimtmac/swift-nio-ssl.git
```

From another directory, use `swift package --package-path /path/to/app config …`. For the repository's browser example that path is `../swift-tailscale-examples/wasm`. Never configure the NIOSSL mirror at this library's package root.

SwiftPM writes `.swiftpm/configuration/mirrors.json` in your package. Commit it with `Package.swift` and `Package.resolved`, and make sure ignore rules and CI checkouts keep it. Mirror files never propagate from a dependency to its consumers, and `Package.resolved` alone does not install mirrors.

The NIOSSL mirror applies to the whole consumer workspace, including native targets built there. Keep native consumers in separate packages to use Apple’s NIOSSL releases.

## Verify

```sh
swift package config get-mirror --original https://github.com/apple/swift-nio-ssl.git
```

This should print the `hiimtmac/swift-nio-ssl` URL. Resolve and package with your normal Wasm SDK arguments, and check that `Package.resolved` names the exact revisions above. SwiftPM may record the original Apple URL for NIOSSL while fetching through the mirror.

Do not patch the checkouts in SwiftPM's build cache. A workspace that used `swift package edit` for earlier snapshots should first run `swift package unedit swift-nio-http2` and `swift package unedit swift-nio-ssl` with its original package and scratch arguments, keeping any intentional local work.

## Swift 6.4.1 WASI runtime and empty Deque

The official Swift 6.4.1 Wasm SDK and Swift Collections 1.7.6 (`88754449`) disagree on the calling convention of `_swift_stdlib_immortalize`. Collections calls it with one pointer when it creates the shared storage for an empty `Deque`. The SDK's compiled runtime expects three parameters. The linker emits a warning and substitutes a function that traps when called. The packaged demo and the Firefox protocol fixture both linked with this warning. The protocol fixture completed.

To check a candidate SDK, build this WASI executable in release mode with the reviewed `DequeModule` product. Run it in a WASI preview 1 runtime.

```swift
import DequeModule

@inline(never)
func makeQueue() -> Deque<Int> { Deque() }

var items = makeQueue()
items.append(7)
print(items.removeFirst())
```

With the 6.4.1 and 6.4.3 Wasm SDKs and the same Collections revision, the browser build prints `wasm-ld: warning: function signature mismatch: _swift_stdlib_immortalize`, and under Node 18.19 the probe traps in `signature_mismatch:_swift_stdlib_immortalize` while initializing the empty storage. The browser protocol suite still passes in Firefox, offline and with the live checks. The issue is resolved when the probe links without that warning and prints `7`, and the packaged example and browser protocol checks pass with the same provider and SDK combination.

## Return to upstream releases

When Apple tags a SwiftNIO release containing the WASI guard, replace the revision constraint with a version requirement or remove the direct dependency if your application only uses SwiftNIO transitively.

When an official NIOSSL release contains its WASI changes, remove the NIOSSL fork declaration and unset its mirror:

```sh
swift package config unset-mirror --original https://github.com/apple/swift-nio-ssl.git
```

Resolve, review the lockfile and rerun your browser checks after each migration.
