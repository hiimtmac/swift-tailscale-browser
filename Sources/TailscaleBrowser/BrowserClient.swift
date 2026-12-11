// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) public import TailscaleBrowserSupport
#endif

public enum BrowserClient {
	/// `identityStorage` keeps the node's identity; the default saves it in
	/// `localStorage`. Pass ``MemoryBrowserIdentityStorage`` to enroll anew on
	/// every page load, or your own ``BrowserIdentityStorage``.
	@MainActor public static func withNode<Value: Sendable>(
		authKey: String = "",
		configuration: BrowserConfiguration = BrowserConfiguration(),
		identityStorage: some BrowserIdentityStorage = .localStorage,
		operation: @escaping @MainActor @Sendable (BrowserNode) async throws(any Error) -> Value
	) async throws(any Error) -> Value {
		BrowserRuntime.install(JavaScriptBrowserProvider(identityStorage: identityStorage))
		return try await BrowserRuntime.withNode(
			authKey: authKey,
			configuration: configuration,
			operation: operation
		)
	}
	/// Pass the same `identityStorage` the node used.
	@MainActor public static func forgetIdentity(
		configuration: BrowserConfiguration = BrowserConfiguration(),
		identityStorage: some BrowserIdentityStorage = .localStorage
	) async throws(BrowserClientError) {
		BrowserRuntime.install(JavaScriptBrowserProvider(identityStorage: identityStorage))
		try await BrowserRuntime.forgetIdentity(configuration: configuration)
	}
	@MainActor public static func withConnection<Value: Sendable>(
		authKey: String = "",
		peerHostname: String,
		configuration: BrowserConfiguration = BrowserConfiguration(),
		identityStorage: some BrowserIdentityStorage = .localStorage,
		operation: @escaping @MainActor @Sendable (BrowserConnection) async throws(any Error) -> Value
	) async throws(any Error) -> Value {
		try await withNode(authKey: authKey, configuration: configuration, identityStorage: identityStorage) { node in
			try await operation(node.connection(to: peerHostname))
		}
	}
}
