// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptEventLoop
import Transport

@main enum WasmBrowser {
	@MainActor static func main() {
		JavaScriptEventLoop.installGlobalExecutor()
		BrowserRuntime.install(JavaScriptBrowserProvider())
	}
}
