// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

/// Opt-in diagnostics for the browser validation pages and the demo's leak
/// check. Only a page that sets `browserTailnetDiagnosticsEnabled` receives
/// them, and they are counts and stage names, never peer or key data.
@MainActor
enum BrowserDiagnostics {
	private static var enabled: Bool { JSObject.global.browserTailnetDiagnosticsEnabled.boolean == true }

	/// Open WebSocket handles, which the leak checks require to return to zero.
	static func publishSocketCount(_ count: Int) {
		guard enabled else { return }
		JSObject.global.browserTailnetSocketCount = .number(Double(count))
	}

	/// The node's current startup stage, reported when a check times out.
	static func publishStage(_ stage: String) {
		guard enabled else { return }
		JSObject.global.browserTailnetFixtureStage = .string(stage)
	}
}
