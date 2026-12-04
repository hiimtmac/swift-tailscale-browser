// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

@JS @MainActor
func runBrowserIdentityStorageChecks() async throws(JSException) -> Int {
	try await BrowserIdentityStorageChecks.run()
}

/// A custom storage that returns whatever the check stages and records writes.
@MainActor
private final class StagedIdentityStorage: BrowserIdentityStorage {
	var staged: String?
	var fails = false
	var creates = 0
	let isSharedAcrossPages = true

	struct Failure: Error {}

	func read(scope: String) throws(any Error) -> String? {
		if fails { throw Failure() }
		return staged
	}
	func create(scope: String, value: String) throws(any Error) {
		if fails { throw Failure() }
		creates += 1
		staged = value
	}
	func remove(scope: String) throws(any Error) {
		if fails { throw Failure() }
		staged = nil
	}
}

/// Pluggable identity storage: the protocol contract of the built-in storages,
/// the provider's bounds around custom storage and page-local Web Lock scoping.
@MainActor
enum BrowserIdentityStorageChecks {
	private static let scope = "validation.example:identity-storage"
	private static let otherScope = "validation.example:identity-storage-other"

	static func run() async throws(JSException) -> Int {
		var checks = 0

		// 1. Memory storage contract: absent, round trip, no overwrite, idempotent removal.
		let memory = MemoryBrowserIdentityStorage()
		try require(!memory.isSharedAcrossPages, "Memory storage claimed to be shared")
		try require(attempt { try memory.read(scope: scope) } == .some(nil), "Memory storage not empty")
		try require(attempt { try memory.create(scope: scope, value: "first") } != nil, "Memory create failed")
		try require(attempt { try memory.read(scope: scope) } == .some("first"), "Memory round trip")
		try require(attempt { try memory.create(scope: scope, value: "second") } == nil, "Memory storage overwrote")
		try require(attempt { try memory.read(scope: otherScope) } == .some(nil), "Memory scopes not isolated")
		try require(attempt { try memory.remove(scope: scope) } != nil, "Memory remove failed")
		try require(attempt { try memory.remove(scope: scope) } != nil, "Memory remove of absent failed")
		try require(attempt { try memory.read(scope: scope) } == .some(nil), "Memory identity remained")
		checks += 1

		// 2. Provider over memory storage, as core drives it: "" means absent.
		let provider = JavaScriptBrowserProvider(identityStorage: memory)
		try require(hostAttempt { try provider.readIdentity(scope: scope) } == "", "Absent identity not empty")
		try require(hostAttempt { try provider.createIdentity(scope: scope, value: "opaque") } != nil, "Create failed")
		try require(hostAttempt { try provider.readIdentity(scope: scope) } == "opaque", "Provider round trip")
		try require(
			hostAttempt { try provider.createIdentity(scope: scope, value: "replacement") } == nil,
			"Provider replaced an identity"
		)
		try require(hostAttempt { try provider.readIdentity(scope: scope) } == "opaque", "Identity was overwritten")
		checks += 1

		// 3. Forgetting works only through the instance the node used.
		let unrelated = JavaScriptBrowserProvider(identityStorage: MemoryBrowserIdentityStorage())
		try require(hostAttempt { try unrelated.readIdentity(scope: scope) } == "", "Memory instances shared state")
		try require(hostAttempt { try provider.removeIdentity(scope: scope) } != nil, "Remove failed")
		try require(hostAttempt { try provider.readIdentity(scope: scope) } == "", "Forgotten identity remained")
		checks += 1

		// 4. The provider refuses out-of-bounds values before custom storage sees them.
		let staged = StagedIdentityStorage()
		let custom = JavaScriptBrowserProvider(identityStorage: staged)
		for invalid in ["", String(repeating: "x", count: 4097)] {
			try require(
				hostAttempt { try custom.createIdentity(scope: scope, value: invalid) } == nil,
				"Invalid identity size accepted"
			)
		}
		try require(staged.creates == 0, "Invalid identity reached storage")
		let largest = String(repeating: "x", count: 4096)
		try require(hostAttempt { try custom.createIdentity(scope: scope, value: largest) } != nil, "Largest identity")
		try require(staged.creates == 1, "Valid identity not stored")
		checks += 1

		// 5. Out-of-bounds values from custom storage never reach core.
		for invalid in ["", String(repeating: "x", count: 4097)] {
			staged.staged = invalid
			try require(hostAttempt { try custom.readIdentity(scope: scope) } == nil, "Invalid stored identity read")
		}
		checks += 1

		// 6. The provider checks existence itself, so custom storage cannot be overwritten.
		staged.staged = "existing"
		try require(
			hostAttempt { try custom.createIdentity(scope: scope, value: "replacement") } == nil,
			"Custom storage overwritten"
		)
		try require(staged.staged == "existing" && staged.creates == 1, "Custom storage was written")
		checks += 1

		// 7. Storage errors surface as redacted host failures.
		staged.fails = true
		try require(hostAttempt { try custom.readIdentity(scope: scope) } == nil, "Read error lost")
		try require(
			hostAttempt { try custom.createIdentity(scope: scope, value: "opaque") } == nil,
			"Create error lost"
		)
		try require(hostAttempt { try custom.removeIdentity(scope: scope) } == nil, "Remove error lost")
		do { _ = try custom.readIdentity(scope: scope) } catch {
			try require(error.message == "Browser host operation failed", "Storage error not redacted")
		}
		checks += 1

		// 8. Lock scopes: shared storage locks the identity; page-local storage locks
		// it per page, stable for the page's lifetime.
		let local = JavaScriptBrowserProvider()
		try require(local.identityStorage.isSharedAcrossPages, "Default storage is not localStorage")
		try require(JavaScriptBrowserProvider.lockScope(scope, sharedAcrossPages: true) == scope, "Shared lock scope")
		let pageScope = JavaScriptBrowserProvider.lockScope(scope, sharedAcrossPages: false)
		try require(pageScope != scope && pageScope.hasPrefix(scope + ":page:"), "Page-local lock scope")
		try require(
			pageScope == JavaScriptBrowserProvider.lockScope(scope, sharedAcrossPages: false),
			"Page-local lock scope changed"
		)
		// Another document holding the identity's lock blocks shared storage only.
		let otherDocument = BrowserNodeLeases(closeTransports: {})
		let held = try await otherDocument.acquire(scope: scope)
		try require(held > 0, "Could not hold the identity lock")
		let blocked = try await hostLease { () async throws(BrowserHostFailure) in
			try await local.acquireLease(scope: scope)
		}
		try require(blocked == 0, "Shared storage ignored another document's lock")
		let pageLease = try await hostLease { () async throws(BrowserHostFailure) in
			try await provider.acquireLease(scope: scope)
		}
		try require(pageLease > 0, "Page-local storage waited for another document")
		try await hostRelease { () async throws(BrowserHostFailure) in try await provider.releaseLease(pageLease) }
		try await otherDocument.release(held)
		checks += 1

		// 9. The localStorage adapter keeps its key format and leaves other data alone.
		let storage = JSObject.global.localStorage.object!
		let key = BrowserIdentityStore.key(scope: scope)
		_ = storage.removeItem!(key)
		_ = storage.setItem!("swift_tailscale.validation.unrelated", "keep")
		defer {
			_ = storage.removeItem!(key)
			_ = storage.removeItem!("swift_tailscale.validation.unrelated")
		}
		let localStorage = LocalStorageBrowserIdentityStorage()
		try require(attempt { try localStorage.read(scope: scope) } == .some(nil), "localStorage not empty")
		try require(attempt { try localStorage.create(scope: scope, value: "opaque") } != nil, "localStorage create")
		try require(storage.getItem!(key).string == "opaque", "localStorage key format")
		try require(attempt { try localStorage.create(scope: scope, value: "next") } == nil, "localStorage overwrote")
		try require(attempt { try localStorage.remove(scope: scope) } != nil, "localStorage remove")
		try require(storage.getItem!(key) == .null, "localStorage identity remained")
		try require(storage.getItem!("swift_tailscale.validation.unrelated").string == "keep", "Unrelated data changed")
		checks += 1

		return checks
	}

	private static func require(_ condition: Bool, _ message: String) throws(JSException) {
		try requireBrowserFixture(condition, "Identity storage: " + message)
	}

	/// The result, or `nil` if the operation threw.
	private static func attempt<Value>(_ operation: () throws(any Error) -> Value) -> Value? {
		do { return try operation() } catch { return nil }
	}

	/// Generic over the error so unannotated closures type-check; any failure is `nil`.
	private static func hostAttempt<Value, Failure: Error>(_ operation: () throws(Failure) -> Value) -> Value? {
		do { return try operation() } catch { return nil }
	}

	private static func hostLease(
		_ operation: () async throws(BrowserHostFailure) -> Int
	) async throws(JSException) -> Int {
		do { return try await operation() } catch { throw JSException(message: "Identity storage: lease failed") }
	}

	private static func hostRelease(
		_ operation: () async throws(BrowserHostFailure) -> Void
	) async throws(JSException) {
		do { try await operation() } catch { throw JSException(message: "Identity storage: release failed") }
	}
}
