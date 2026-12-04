// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) import TailscaleBrowserSupport
#endif
import JavaScriptKit

/// Web Locks supplies exclusion across documents. Lifecycle events invalidate
/// transports without relinquishing ownership behind the active Swift scope.
@MainActor
final class BrowserNodeLeases {
	private let locks: () throws(JSException) -> JSObject
	private let events: JSObject
	private let closeTransports: @MainActor () -> Void
	private var serial = 0
	private var leases: [Int: BrowserHostLease] = [:]
	/// Set while a Web Lock request is outstanding, so a second acquisition
	/// that starts during the suspension is refused too.
	private var acquiring = false

	init(
		locks: @escaping () throws(JSException) -> JSObject = {
			guard let navigator = try BrowserJavaScript.get(.global, "navigator").object,
				let locks = try BrowserJavaScript.get(navigator, "locks").object
			else { throw JSException(message: "Browser node ownership requires Web Locks in a secure context") }
			return locks
		},
		events: JSObject = .global,
		closeTransports: @escaping @MainActor () -> Void
	) {
		self.locks = locks
		self.events = events
		self.closeTransports = closeTransports
	}

	var resourceCount: Int { leases.count }

	/// `scope` names the identity. Only one node, or identity removal, runs
	/// per page at a time: the page's WebSocket and fetch transport is shared,
	/// and ending one scope cancels every pending operation in it, so a second
	/// concurrent node lost its sockets whenever the first finished. A second
	/// scope reports 0, which callers surface as `identityInUse`.
	func acquire(scope: String) async throws(JSException) -> Int {
		guard leases.isEmpty, !acquiring else { return 0 }
		acquiring = true
		defer { acquiring = false }
		let lease = BrowserHostLease(events: events, closeTransports: closeTransports)
		guard try await lease.acquire(locks: locks(), name: "swift_tailscale.browser.identity.owner.v1:" + scope)
		else {
			return 0
		}
		serial += 1
		leases[serial] = lease
		return serial
	}

	func release(_ id: Int) async throws(JSException) {
		guard let lease = leases.removeValue(forKey: id) else { return }
		try await lease.release()
	}
}
