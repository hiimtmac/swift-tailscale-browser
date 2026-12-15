// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

// Validation-only: opens the loopback fixture's control endpoint through the
// adapter's host transport, so enrollment checks use the production socket path.
extension BrowserHostTransport {
	/// Same-origin `http://127.0.0.1` fixtures only.
	func openFixtureControl(origin base: String, handshake: String) async throws(JSException) -> Int {
		let origin = try BrowserJavaScript.construct(JSObject.global.URL.object!, [base])
		guard origin.origin.string == JSObject.global.location.origin.string,
			origin.hostname.string == "127.0.0.1", origin.protocol.string == "http:"
		else { throw JSException(message: "Expected loopback fixture origin") }
		let url = try BrowserJavaScript.construct(JSObject.global.URL.object!, ["/control/ts2021", origin])
		url.protocol = .string("ws:")
		try BrowserJavaScript.call(url.searchParams.object!, "set", ["X-Tailscale-Handshake", handshake])
		return try await open(url.href.string!, subprotocol: "tailscale-control-protocol")
	}
}
