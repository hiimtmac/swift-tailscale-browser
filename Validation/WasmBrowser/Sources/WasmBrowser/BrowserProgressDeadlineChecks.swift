// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

/// Streaming exchanges time out only without progress; application callbacks
/// pause the deadline. Margins are several timer periods wide.
@MainActor
enum BrowserProgressDeadlineChecks {
	static func run() async throws(JSException) -> Int {
		let clock = BrowserClock()
		do {
			// Progress every 40 ms keeps a 100 ms deadline alive well past 100 ms.
			let steady = BrowserProgressDeadline(clock: clock, timeout: .milliseconds(100))
			let start = clock.now
			let rounds = try await steady.run { () async throws(any Error) -> Int in
				for _ in 0..<10 {
					try await clock.sleep(for: .milliseconds(40))
					steady.progress()
				}
				return 10
			}
			try requireBrowserFixture(
				rounds == 10 && start.duration(to: clock.now) >= .milliseconds(400),
				"Progress expired"
			)
			// Silence beyond the deadline fails with timedOut.
			let idle = BrowserProgressDeadline(clock: clock, timeout: .milliseconds(100))
			var timedOut = false
			do {
				_ = try await idle.run { () async throws(any Error) -> Bool in
					try await clock.sleep(for: .milliseconds(400))
					return true
				}
			} catch BrowserClientError.timedOut { timedOut = true }
			try requireBrowserFixture(timedOut, "Idle exchange did not time out")
			// Time spent in an application callback does not count.
			let paused = BrowserProgressDeadline(clock: clock, timeout: .milliseconds(100))
			let finished = try await paused.run { () async throws(any Error) -> Bool in
				try await paused.paused { () async throws(any Error) in try await clock.sleep(for: .milliseconds(400)) }
				return true
			}
			try requireBrowserFixture(finished, "Paused callback timed out")
			return 3
		} catch let error as JSException { throw error } catch {
			throw JSException(message: "Progress deadline check: \(error)")
		}
	}
}
