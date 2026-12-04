# 32-bit payload checksum regression

The initial browser HTTPS fixture stalled with its exported promise still pending. Chromium's `Runtime.exceptionThrown` event exposed `RuntimeError: unreachable` in `Sum16BitWords.addNativeOrder`, called while encoding the first TCP packet carrying a TLS ClientHello. Host timers continued firing after the Swift task trapped; that did not establish that its watchdog resumed.

The native-order checksum path starts at 192 payload bytes. Its old chunk bound converted `UInt32.max` to `Int`, which traps on 32-bit Wasm. Small HTTP payloads used the scalar path and did not expose the defect. The bound now clamps to the target's representable `Int`. A 32-bit span contains at most `Int.max / 4` four-byte words, so it always fits in one chunk. It retains the vectorized loop and normal checksum semantics; no platform fallback or diagnostic suppression is needed.

This package compiles the exact production Wire sources. Its independent network-byte-order oracle covers 17 lengths, four alignments and three patterns, including the 191/192/193-byte boundary, MTU sizes and larger TLS records. On Swift 6.4.1's official ordinary Wasm SDK, the original source traps and the fixed source passes all **204 checks** with `Int.bitWidth == 32`.

```sh
python3 Validation/WasmBrowser/prepare-core-links.py   # links Sources/Wire from swift-tailscale
swift build --package-path Validation/WasmBrowser/known-failures/Checksum \
  --scratch-path "$PWD/.build/wasm-checksum-probe" \
  --swift-sdks-path "$PWD/../swift-tailscale/.build/embedded-sdk" --swift-sdk swift-6.4.1-RELEASE_wasm \
  --product ChecksumProbe -c release
node -e 'const fs = require("node:fs"); const { WASI } = require("node:wasi"); const wasi = new WASI({ version: "preview1", args: ["ChecksumProbe"], env: {}, preopens: {} }); WebAssembly.instantiate(fs.readFileSync(".build/wasm-checksum-probe/out/Products/Release-webassembly-wasm32/ChecksumProbe.wasm"), { wasi_snapshot_preview1: wasi.wasiImport }).then(({instance}) => wasi.start(instance));'
```

The path above is Swift Build's release product layout. Native-driver outputs use a different layout. This focused regression does not establish complete browser HTTPS, Embedded networking or unchanged native performance.
