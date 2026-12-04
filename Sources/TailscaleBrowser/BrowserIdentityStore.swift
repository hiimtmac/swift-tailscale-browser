// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) import TailscaleBrowserSupport
#endif
import JavaScriptKit

/// Opaque, bounded persistence only. Key parsing stays in BrowserIdentity;
/// authorization keys never reach this store. Callers hold the node lease.
/// Private keys are ordinary localStorage data readable by same-origin script.
@MainActor
struct BrowserIdentityStore {
	/// The single unscoped entry used before identities were keyed by control
	/// server and name. Only the default hosted identity adopts it.
	static let legacyKey = "swift_tailscale.browser.validation.identity.v1"
	static let defaultKey = key(scope: BrowserConfiguration().identityScope)

	static func key(scope: String) -> String { "swift_tailscale.browser.identity.v1:" + scope }

	let key: String
	private let adoptsLegacy: Bool
	private let storage: @MainActor () throws(JSException) -> JSObject

	init(
		key: String = Self.defaultKey,
		storage: @escaping @MainActor () throws(JSException) -> JSObject = {
			guard let storage = try BrowserJavaScript.get(.global, "localStorage").object else {
				throw JSException(message: "Browser identity storage unavailable")
			}
			return storage
		}
	) {
		self.key = key
		adoptsLegacy = key == Self.defaultKey
		self.storage = storage
	}

	func read() throws(JSException) -> String {
		let source = try storage()
		var value = try BrowserJavaScript.call(source, "getItem", [key])
		if value == .null, adoptsLegacy {
			value = try BrowserJavaScript.call(source, "getItem", [Self.legacyKey])
			if value == .null { return "" }
			let text = try Self.validated(value)
			try BrowserJavaScript.call(source, "setItem", [key, text])
			try BrowserJavaScript.call(source, "removeItem", [Self.legacyKey])
			return text
		}
		if value == .null { return "" }
		return try Self.validated(value)
	}

	func create(_ value: String) throws(JSException) {
		guard !value.isEmpty, value.utf16.count <= 4096 else {
			throw JSException(message: "Invalid browser identity size")
		}
		let destination = try storage()
		guard try BrowserJavaScript.call(destination, "getItem", [key]) == .null else {
			throw JSException(message: "Browser identity already exists")
		}
		try BrowserJavaScript.call(destination, "setItem", [key, value])
	}

	/// Deletes the saved identity so the next connection enrolls a new node.
	func remove() throws(JSException) {
		let destination = try storage()
		try BrowserJavaScript.call(destination, "removeItem", [key])
		if adoptsLegacy { try BrowserJavaScript.call(destination, "removeItem", [Self.legacyKey]) }
	}

	private static func validated(_ value: JSValue) throws(JSException) -> String {
		guard let text = value.string, !text.isEmpty, text.utf16.count <= 4096 else {
			throw JSException(message: "Invalid stored browser identity")
		}
		return text
	}
}
