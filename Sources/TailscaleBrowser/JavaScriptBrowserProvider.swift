// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit
#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) import TailscaleBrowserSupport
#endif

@MainActor
struct JavaScriptBrowserProvider: BrowserHostProvider {
	let identityStorage: any BrowserIdentityStorage

	init(identityStorage: any BrowserIdentityStorage = LocalStorageBrowserIdentityStorage()) {
		self.identityStorage = identityStorage
	}

	var isOnline: Bool { BrowserHost.isOnline }
	func diagnose(_ stage: String) {
		if JSObject.global.browserTailnetDiagnosticsEnabled.boolean == true {
			JSObject.global.browserTailnetFixtureStage = .string(stage)
		}
	}
	func sleep(until deadline: ContinuousClock.Instant) async throws(any Error) {
		try await JavaScriptBrowserClock().sleep(until: deadline, tolerance: .zero)
	}
	func waitForNetworkChange() async { await BrowserHost.networkChanged.wait() }
	func fetchText(_ url: String) async throws(BrowserHostFailure) -> String {
		do { return try await BrowserHost.transport.fetchText(url) } catch { throw Self.failure(error) }
	}
	func openControl(url: String, handshake: String) async throws(BrowserHostFailure) -> Int {
		do { return try await BrowserHost.transport.openControl(url: url, handshake: handshake) } catch {
			throw Self.failure(error)
		}
	}
	func open(_ url: String, subprotocol: String) async throws(BrowserHostFailure) -> Int {
		do { return try await BrowserHost.transport.open(url, subprotocol: subprotocol) } catch {
			throw Self.failure(error)
		}
	}
	func read(_ id: Int, maximum: Int, idle: Bool) async throws(BrowserHostFailure) -> [UInt8] {
		do { return try await BrowserHost.transport.read(id, maximum: maximum, idle: idle) } catch {
			throw Self.failure(error)
		}
	}
	func write(_ id: Int, bytes: [UInt8]) async throws(BrowserHostFailure) {
		do { try await BrowserHost.transport.write(id, bytes: bytes) } catch { throw Self.failure(error) }
	}
	func release(_ id: Int) { BrowserHost.transport.release(id) }
	func cancelPendingOperations() { BrowserHost.transport.cancelPendingOperations() }
	func acquireLease(scope: String) async throws(BrowserHostFailure) -> Int {
		let lockScope = Self.lockScope(scope, sharedAcrossPages: identityStorage.isSharedAcrossPages)
		do { return try await BrowserHost.leases.acquire(scope: lockScope) } catch { throw Self.failure(error) }
	}
	func releaseLease(_ id: Int) async throws(BrowserHostFailure) {
		do { try await BrowserHost.leases.release(id) } catch { throw Self.failure(error) }
	}
	// Core treats "" as absent. Values are bounded in both directions so a
	// custom storage can neither feed core oversized input nor replace keys.
	func readIdentity(scope: String) throws(BrowserHostFailure) -> String {
		do {
			guard let value = try identityStorage.read(scope: scope) else { return "" }
			guard BrowserIdentityLimits.isValid(value) else { throw BrowserIdentityStorageFailure.invalidValue }
			return value
		} catch { throw Self.failure(error) }
	}
	func createIdentity(scope: String, value: String) throws(BrowserHostFailure) {
		do {
			guard BrowserIdentityLimits.isValid(value) else { throw BrowserIdentityStorageFailure.invalidValue }
			guard try identityStorage.read(scope: scope) == nil else { throw BrowserIdentityStorageFailure.exists }
			try identityStorage.create(scope: scope, value: value)
		} catch { throw Self.failure(error) }
	}
	func removeIdentity(scope: String) throws(BrowserHostFailure) {
		do { try identityStorage.remove(scope: scope) } catch { throw Self.failure(error) }
	}
	/// Page-local identities lock per page: other tabs cannot see them, so they
	/// must not wait for this one. The one-node-per-page rule still applies.
	static func lockScope(_ scope: String, sharedAcrossPages: Bool) -> String {
		sharedAcrossPages ? scope : scope + ":page:" + BrowserHost.pageID
	}
	private static func failure(_ error: any Error) -> BrowserHostFailure {
		BrowserHostFailure(message: "Browser host operation failed")
	}
}
