// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

// Keep BridgeJS exports' typed JavaScript error boundary separate from core
// networking errors, preserving every fixture assertion and bounded read.
@MainActor
func requireBrowserFixture(_ condition: Bool, _ message: String) throws(JSException) {
	if !condition { throw JSException(message: message) }
}

@MainActor
func browserFixtureReadExactly(_ handle: Int, count: Int) async throws(JSException) -> [UInt8] {
	do {
		return try await browserReadExactly(handle, count: count)
	} catch {
		throw JSException(message: error.message)
	}
}
