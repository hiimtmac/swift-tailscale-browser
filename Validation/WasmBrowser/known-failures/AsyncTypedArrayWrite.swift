// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

// Copy into Sources/WasmBrowser to reproduce the generated _bjs_awaitPromise
// concurrency diagnostic under the package's unchanged Swift 6 settings.
@JSFunction(from: .snippet("/JavaScript/browser-transport.mjs"))
func browserWriteSocket(_ handle: Int, _ bytes: JSUint8Array) async throws(JSException)
