// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

/// Browser timers have explicit cancellation. The executor's delayed-job API
/// cannot return a timer handle, so cancelling a plain Task.sleep may leave
/// its host timer queued. Per-read deadlines must release that host resource.
struct JavaScriptBrowserClock: Clock {
	typealias Instant = ContinuousClock.Instant

	var now: Instant { ContinuousClock().now }
	var minimumResolution: Duration { ContinuousClock().minimumResolution }

	func sleep(until deadline: Instant, tolerance: Duration?) async throws(any Error) {
		try await Self.sleepOnBrowser(until: deadline)
	}

	@MainActor
	private static func sleepOnBrowser(until deadline: Instant) async throws(any Error) {
		let clock = ContinuousClock()
		try Task.checkCancellation()
		while clock.now < deadline {
			let remaining = clock.now.duration(to: deadline).components
			let milliseconds = min(
				2_147_483_647,  // setTimeout maximum delay, 2^31 - 1 ms.
				max(0, Double(remaining.seconds) * 1000 + Double(remaining.attoseconds) / 1_000_000_000_000_000)
			)
			let (stream, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
			let callback = JSClosure { _ in
				signal.yield(())
				signal.finish()
				return .undefined
			}
			defer { signal.finish() }
			let timer = try BrowserJavaScript.call(.global, "setTimeout", [callback, milliseconds])
			defer {
				do { try BrowserJavaScript.call(.global, "clearTimeout", [timer]) } catch {
					// Native clearTimeout is nonthrowing for its own returned handle.
				}
			}
			var iterator = stream.makeAsyncIterator()
			_ = await iterator.next()
			try Task.checkCancellation()
		}
	}
}
