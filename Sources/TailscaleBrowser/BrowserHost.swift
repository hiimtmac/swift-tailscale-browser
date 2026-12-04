// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) import TailscaleBrowserSupport
#endif
import JavaScriptKit

/// One browser host per Wasm instance. Web Locks coordinates ownership with
/// other documents; the transport registry owns this instance's host resources.
@MainActor
enum BrowserHost {
	static let transport = BrowserHostTransport(clock: BrowserClock())
	/// Pulsed on `online` and page lifecycle recovery so reconnect delays end early.
	static let networkChanged = BrowserStateSignal()
	static let leases = BrowserNodeLeases(closeTransports: {
		transport.cancelPendingOperations()
		networkChanged.pulse()
	})

	/// Distinguishes this Wasm instance's page-local Web Locks from other tabs'.
	static let pageID = String(UInt64.random(in: .min ... .max), radix: 16)

	/// `navigator.onLine` is only a hint: false reliably means offline, while
	/// true may still mean no route. Missing support counts as online.
	static var isOnline: Bool {
		JSObject.global.navigator.object?.onLine.boolean ?? true
	}
}
