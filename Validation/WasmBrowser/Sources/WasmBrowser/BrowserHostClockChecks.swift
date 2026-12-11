// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

@MainActor
enum BrowserHostClockChecks {
	static func run() async throws(JSException) -> Int {
		let fixture = JSObject.global.browserSwiftHostFixture.object!
		let clock = BrowserClock()
		_ = fixture.startClockTracking!()
		defer { _ = fixture.stopClockTracking!() }
		do {
			try await withThrowingTaskGroup(of: Void.self) { group in
				group.addTask { @MainActor @Sendable in
					do { try await clock.sleep(for: .seconds(15)) } catch is CancellationError { return }
					throw JSException(message: "Browser clock ignored cancellation")
				}
				_ = try await BrowserJavaScript.value(BrowserJavaScript.call(fixture, "timerStarted"))
				group.cancelAll()
				try await group.waitForAll()
			}
			try requireBrowserFixture(fixture.pendingTimers.number == 0, "Cancelled host timer retained")
			let start = clock.now
			try await clock.sleep(for: .milliseconds(5))
			try requireBrowserFixture(start.duration(to: clock.now) >= .milliseconds(5), "Host timer fired early")
			try requireBrowserFixture(fixture.pendingTimers.number == 0, "Completed host timer retained")
			return 2
		} catch let error as JSException { throw error } catch {
			throw JSException(message: "Host clock check: \(error)")
		}
	}
}
