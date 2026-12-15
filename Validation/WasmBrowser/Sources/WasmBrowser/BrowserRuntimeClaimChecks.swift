// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

@JS @MainActor
func runBrowserRuntimeClaimChecks() async throws(JSException) -> Int {
	try await BrowserRuntimeClaimChecks.run()
}

/// Records identity and lease calls; its lease waits until the check grants it.
@MainActor
private final class RecordingProvider: BrowserHostProvider {
	private let base: any BrowserHostProvider
	var calls: [String] = []
	/// Fails identity reads, so a node fails to start without the network.
	var failIdentity = false
	/// Fails lease release after recording it.
	var failRelease = false
	private var grant: CheckedContinuation<Int, Never>?

	init(base: any BrowserHostProvider) { self.base = base }

	var leaseRequested: Bool { grant != nil }
	func grantLease(_ id: Int) {
		grant?.resume(returning: id)
		grant = nil
	}

	var isOnline: Bool { base.isOnline }
	func diagnose(_ stage: String) { base.diagnose(stage) }
	func sleep(until: ContinuousClock.Instant) async throws(any Error) { try await base.sleep(until: until) }
	func waitForNetworkChange() async { await base.waitForNetworkChange() }
	func fetchText(_ url: String) async throws(BrowserHostFailure) -> String { try await base.fetchText(url) }
	func openControl(url: String, handshake: String) async throws(BrowserHostFailure) -> Int {
		try await base.openControl(url: url, handshake: handshake)
	}
	func open(_ url: String, subprotocol: String) async throws(BrowserHostFailure) -> Int {
		try await base.open(url, subprotocol: subprotocol)
	}
	func read(_ id: Int, maximum: Int, idle: Bool) async throws(BrowserHostFailure) -> [UInt8] {
		try await base.read(id, maximum: maximum, idle: idle)
	}
	func write(_ id: Int, bytes: [UInt8]) async throws(BrowserHostFailure) { try await base.write(id, bytes: bytes) }
	func release(_ id: Int) { base.release(id) }
	func cancelPendingOperations() { base.cancelPendingOperations() }
	func acquireLease(scope: String) async throws(BrowserHostFailure) -> Int {
		calls.append("acquireLease")
		return await withCheckedContinuation { grant = $0 }
	}
	func releaseLease(_ id: Int) async throws(BrowserHostFailure) {
		calls.append("releaseLease")
		if failRelease { throw BrowserHostFailure(message: "release failed") }
	}
	func readIdentity(scope: String) throws(BrowserHostFailure) -> String {
		calls.append("readIdentity")
		if failIdentity { throw BrowserHostFailure(message: "identity unavailable") }
		return ""
	}
	func createIdentity(scope: String, value: String) throws(BrowserHostFailure) { calls.append("createIdentity") }
	func removeIdentity(scope: String) throws(BrowserHostFailure) { calls.append("removeIdentity") }
}

/// A refused browser operation must not change the storage of one suspended in
/// its lease, and a finished operation must not leave its provider installed.
@MainActor
enum BrowserRuntimeClaimChecks {
	static func run() async throws(JSException) -> Int {
		var checks = 0
		guard let installed = BrowserCoreHost.installedProvider else {
			throw JSException(message: "Runtime claim: no installed provider")
		}
		// A class marker stands in for the installed provider so identity is comparable.
		let marker = RecordingProvider(base: installed)
		BrowserRuntime.install(marker)
		defer { BrowserRuntime.install(installed) }
		let configuration = BrowserConfiguration(identityName: "runtime-claim")
		let first = RecordingProvider(base: installed)
		let second = RecordingProvider(base: installed)

		// 1. A removal suspended in its lease keeps the page; a second removal, a
		// second node and an invalid configuration are refused without touching
		// the provider in use.
		async let suspended: Void = BrowserRuntime.forgetIdentity(configuration: configuration, provider: first)
		var turns = 0
		while !first.leaseRequested {
			turns += 1
			try require(turns < 1_000, "Lease was never requested")
			await Task.yield()
		}
		try require(
			await outcome { () async throws(any Error) in
				try await BrowserRuntime.forgetIdentity(configuration: configuration, provider: second)
			} == .identityInUse,
			"Concurrent removal admitted"
		)
		try require(
			await outcome { () async throws(any Error) in
				try await BrowserRuntime.withNode(configuration: configuration, provider: second) { _ in }
			} == .identityInUse,
			"Concurrent node admitted"
		)
		try require(
			await outcome { () async throws(any Error) in
				try await BrowserRuntime.forgetIdentity(
					configuration: BrowserConfiguration(identityName: "invalid name"),
					provider: second
				)
			} == .invalidConfiguration,
			"Invalid configuration not rejected first"
		)
		try require(second.calls.isEmpty, "Refused operation reached its provider")
		try require(BrowserCoreHost.installedProvider as AnyObject === first, "Refused operation replaced the provider")
		checks += 1

		// 2. The suspended removal finishes through its own provider only.
		first.grantLease(1)
		do { try await suspended } catch { throw JSException(message: "Runtime claim: removal failed") }
		try require(
			first.calls == ["acquireLease", "removeIdentity", "releaseLease"],
			"Removal did not use its own provider"
		)
		try require(second.calls.isEmpty, "Another provider was used")
		checks += 1

		// 3. The previous provider returns, and the page can be claimed again.
		try require(BrowserCoreHost.installedProvider as AnyObject === marker, "Provider retained")
		async let next: Void = BrowserRuntime.forgetIdentity(configuration: configuration, provider: second)
		turns = 0
		while !second.leaseRequested {
			turns += 1
			try require(turns < 1_000, "Sequential lease was never requested")
			await Task.yield()
		}
		second.grantLease(1)
		do { try await next } catch { throw JSException(message: "Runtime claim: sequential removal failed") }
		try require(second.calls == ["acquireLease", "removeIdentity", "releaseLease"], "Sequential removal")
		try require(BrowserCoreHost.installedProvider as AnyObject === marker, "Provider retained")
		try require(marker.calls.isEmpty, "The installed provider was used")
		checks += 1

		// 4. A node that fails to start releases its lease once, and a failing
		// release does not replace the node's error.
		let failing = RecordingProvider(base: installed)
		failing.failIdentity = true
		failing.failRelease = true
		async let failed = outcome { () async throws(any Error) in
			try await BrowserRuntime.withNode(configuration: configuration, provider: failing) { _ in }
		}
		turns = 0
		while !failing.leaseRequested {
			turns += 1
			try require(turns < 1_000, "Failing node's lease was never requested")
			await Task.yield()
		}
		failing.grantLease(1)
		try require(await failed == .connectionFailed, "A release failure replaced the node's error")
		try require(failing.calls.filter { $0 == "releaseLease" }.count == 1, "Lease released more than once")
		try require(BrowserCoreHost.installedProvider as AnyObject === marker, "Provider retained after failure")
		checks += 1
		return checks
	}

	private static func outcome(_ operation: () async throws(any Error) -> Void) async -> BrowserClientError? {
		do {
			try await operation()
			return nil
		} catch let error as BrowserClientError { return error } catch { return nil }
	}

	private static func require(_ condition: Bool, _ message: String) throws(JSException) {
		try requireBrowserFixture(condition, "Runtime claim: " + message)
	}
}
