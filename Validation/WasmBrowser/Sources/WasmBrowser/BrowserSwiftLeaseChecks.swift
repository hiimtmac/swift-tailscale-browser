// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit
import Synchronization

@JS @MainActor
func runBrowserSwiftLeaseChecks() async throws(JSException) -> Int {
	try await BrowserSwiftLeaseChecks.run()
}

@MainActor
enum BrowserSwiftLeaseChecks {
	private static var fixture: JSObject { JSObject.global.browserSwiftHostFixture.object! }

	static func run() async throws(JSException) -> Int {
		var closes = 0
		let first = BrowserNodeLeases(locks: { fixture.locks.object! }, events: fixture.events.object!) { closes += 1 }
		let second = BrowserNodeLeases(locks: { fixture.locks.object! }, events: fixture.events.object!) { closes += 1 }
		let owner = try await first.acquire(scope: "validation")
		try requireBrowserFixture(owner > 0, "Ownership unavailable")
		try await requireBrowserFixture(second.acquire(scope: "validation") == 0, "Duplicate node ownership")
		for name in ["pagehide", "pageshow", "online"] { _ = fixture.emit!(name, true) }
		try requireBrowserFixture(closes == 3, "Lifecycle recovery notifications")
		_ = fixture.emit!("pageshow", false)
		try requireBrowserFixture(closes == 3, "Ordinary pageshow recovered unnecessarily")
		try await requireBrowserFixture(
			second.acquire(scope: "validation") == 0,
			"Lifecycle event released identity"
		)
		try await first.release(owner); try await first.release(owner)
		try requireBrowserFixture(first.resourceCount == 0, "Retained lease")
		let replacement = try await second.acquire(scope: "validation")
		try requireBrowserFixture(replacement > 0, "Sequential reacquisition failed")
		try await second.release(replacement)
		let before = closes
		_ = fixture.emit!("online", true)
		try requireBrowserFixture(closes == before, "Released listeners still active")
		let unsupported = BrowserNodeLeases(
			locks: { () throws(JSException) in
				throw JSException(message: "Web Locks unavailable")
			},
			closeTransports: {}
		)
		var rejected = false
		do { _ = try await unsupported.acquire(scope: "validation") } catch { rejected = true }
		try requireBrowserFixture(rejected, "Unsupported Web Locks accepted")
		_ = fixture.delayRelease!()
		let delayed = try await first.acquire(scope: "validation")
		let released = Mutex(false)
		do {
			try await withThrowingTaskGroup(of: Void.self) { group in
				group.addTask { @MainActor @Sendable in
					try await first.release(delayed)
					released.withLock { $0 = true }
				}
				group.addTask { @MainActor @Sendable in
					_ = try await BrowserJavaScript.value(BrowserJavaScript.call(fixture, "waitForRelease"))
					defer { _ = fixture.finishRelease!() }
					try requireBrowserFixture(
						!released.withLock({ $0 }) && fixture.locks.object!.held.boolean == true,
						"Early lock release"
					)
				}
				try await group.waitForAll()
			}
		} catch let error as JSException { throw error } catch { throw JSException(message: "Lease checks: \(error)") }
		try requireBrowserFixture(fixture.locks.object!.held.boolean == false, "Lock release barrier failed")
		let next = try await first.acquire(scope: "validation")
		try requireBrowserFixture(next > 0, "Immediate reacquisition after release barrier")
		try await first.release(next)
		// Also execute the same implementation against actual browser Web Locks.
		let actual = BrowserNodeLeases(closeTransports: {})
		for _ in 0..<2 {
			let id = try await actual.acquire(scope: "validation")
			try requireBrowserFixture(id > 0, "Real browser lock unavailable")
			try await requireBrowserFixture(actual.acquire(scope: "validation") == 0, "Real browser duplicate lock")
			// One node per page: the page's transport is shared, so a
			// second identity waits until the first scope ends.
			try await requireBrowserFixture(
				actual.acquire(scope: "validation-other") == 0,
				"Second identity scope admitted in the same page"
			)
			try await actual.release(id)
			let other = try await actual.acquire(scope: "validation-other")
			try requireBrowserFixture(other > 0, "Distinct identity scope blocked after release")
			try await actual.release(other)
		}
		try requireBrowserFixture(actual.resourceCount == 0, "Real browser lock retained")
		return 8
	}
}
