// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

/// Where a browser node keeps its serialized identity between connections.
///
/// The identity is an opaque string of at most 4096 UTF-16 code units that holds
/// the node's private keys. Core creates, parses and validates it; an
/// implementation only stores it. Authorization keys never reach storage.
///
/// `scope` identifies the control server and identity name, for example
/// `controlplane.tailscale.com:default`. Namespace it if the backing store is
/// shared with other data.
///
/// Requirements:
/// - `read` returns `nil` when no identity exists for `scope`.
/// - `create` fails if an identity already exists for `scope`; it never overwrites.
/// - `remove` succeeds when nothing exists.
/// - Throw for any storage failure. The node reports it as a connection failure
///   and never logs the value or the error.
///
/// The library checks the size of values in both directions and refuses to
/// create over an existing identity, so a faulty implementation cannot feed core
/// an oversized value or silently replace keys.
@MainActor
public protocol BrowserIdentityStorage: Sendable {
	/// Whether other documents of this origin see the same identities.
	///
	/// When `true`, a Web Lock named after the scope ensures only one document
	/// runs a node with an identity at a time. When `false`, the lock is scoped
	/// to this page, so other tabs never wait for it.
	var isSharedAcrossPages: Bool { get }
	func read(scope: String) throws(any Error) -> String?
	func create(scope: String, value: String) throws(any Error)
	func remove(scope: String) throws(any Error)
}

/// Saves identities in `localStorage`, so a node keeps its identity across
/// reloads and tabs of the same origin. This is the default.
///
/// Private keys are ordinary `localStorage` data, readable by any same-origin script.
@MainActor
public struct LocalStorageBrowserIdentityStorage: BrowserIdentityStorage {
	public init() {}
	public var isSharedAcrossPages: Bool { true }

	public func read(scope: String) throws(any Error) -> String? {
		let text = try store(scope).read()
		return text.isEmpty ? nil : text
	}

	public func create(scope: String, value: String) throws(any Error) { try store(scope).create(value) }
	public func remove(scope: String) throws(any Error) { try store(scope).remove() }

	private func store(_ scope: String) -> BrowserIdentityStore {
		BrowserIdentityStore(key: BrowserIdentityStore.key(scope: scope))
	}
}

/// Keeps identities only in this page's memory. Every page load enrolls a new
/// node, and nothing is written to browser storage.
///
/// Combine with `BrowserConfiguration(ephemeral: true)` so control removes the
/// abandoned node after the page closes. Pass the same instance to
/// `BrowserClient.forgetIdentity` that the node used; a different instance
/// holds no identities.
@MainActor
public final class MemoryBrowserIdentityStorage: BrowserIdentityStorage {
	private var values: [String: String] = [:]

	public init() {}
	public var isSharedAcrossPages: Bool { false }

	public func read(scope: String) throws(any Error) -> String? { values[scope] }

	public func create(scope: String, value: String) throws(any Error) {
		guard values[scope] == nil else { throw BrowserIdentityStorageFailure.exists }
		values[scope] = value
	}

	public func remove(scope: String) throws(any Error) { values[scope] = nil }
}

extension BrowserIdentityStorage where Self == LocalStorageBrowserIdentityStorage {
	/// Saves identities in `localStorage`. See ``LocalStorageBrowserIdentityStorage``.
	public static var localStorage: Self { Self() }
}

enum BrowserIdentityStorageFailure: Error {
	case exists
	case invalidValue
}

enum BrowserIdentityLimits {
	static let maximumLength = 4096

	static func isValid(_ value: String) -> Bool {
		!value.isEmpty && value.utf16.count <= maximumLength
	}
}
