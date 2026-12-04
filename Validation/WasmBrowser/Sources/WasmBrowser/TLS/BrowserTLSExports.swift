// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import Transport

@JS @MainActor
func runBrowserTLS() async throws(JSException) -> Int {
	do { return try BrowserTLSChecks.run() } catch { throw JSException(message: "Browser verified TLS checks failed") }
}

@JS @MainActor
func runBrowserHTTPS() async throws(JSException) -> String {
	let first = try await runBrowserTCPFixture(secure: true)
	#if BROWSER_HTTP2_PROBE
		_ = try await runBrowserTCPFixture(secure: true, ipv6: true)
		_ = try await runBrowserTCPFixture(secure: true, earlyResponse: true)
	#endif
	return first
}
