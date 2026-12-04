// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import NIOCore
import Synchronization
import Transport

@MainActor
enum BrowserLoopDriverChecks {
	static func run() async throws(JSException) {
		do {
			for cancelDriver in [false, true] {
				JSObject.global.browserLoopFixtureStage = .string(cancelDriver ? "cancellation" : "deadline")
				let clock = BrowserManualClock()
				let loop = BrowserEventLoop(clock: clock)
				defer { loop.shutdown() }
				let (events, signal) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingOldest(2))
				defer { signal.finish() }
				let order = Mutex<[Int]>([])
				try await withThrowingTaskGroup(of: Int.self) { group in
					group.addTask {
						try await loop.drive(); return 0
					}
					group.addTask {
						var iterator = events.makeAsyncIterator()
						_ = loop.scheduleTask(in: .nanoseconds(10)) {
							order.withLock { $0.append(1) }
							signal.yield(1)
						}
						guard await clock.waitForSleepers(1) else { throw BrowserLoopDriverError.runaway }
						var duplicateRejected = false
						do throws(BrowserLoopDriverError) { try await loop.drive() } catch {
							if case .alreadyRunning = error { duplicateRejected = true }
						}
						guard duplicateRejected else { throw BrowserLoopDriverError.runaway }
						if cancelDriver { return 1 }
						await clock.advance(by: .nanoseconds(10))
						guard await iterator.next() == 1 else { throw BrowserLoopDriverError.runaway }
						loop.execute {
							order.withLock { $0.append(2) }; signal.yield(2)
						}
						guard await iterator.next() == 2 else { throw BrowserLoopDriverError.runaway }
						loop.shutdown()
						return 1
					}
					group.addTask {
						try await ContinuousClock().sleep(for: .seconds(15))
						throw BrowserLoopDriverError.runaway
					}
					while let value = try await group.next() { if value == 1 { break } }
					group.cancelAll()
					while !group.isEmpty { do { _ = try await group.next() } catch is CancellationError {} }
				}
				try requireBrowserFixture(
					order.withLock { $0 } == (cancelDriver ? [] : [1, 2]),
					"Automatic browser loop work order"
				)
				let pending = await clock.pendingSleepCount
				try requireBrowserFixture(pending == 0, "Browser loop driver leaked a clock sleep")
			}
			JSObject.global.browserLoopFixtureStage = .string("complete")
		} catch { throw JSException(message: "Automatic browser loop checks failed") }
	}
}

// Real browser deadline integration, distinct from deterministic injected time.
@JS @MainActor
func runBrowserClock() async throws(JSException) -> Double {
	let clock = ContinuousClock()
	let start = clock.now
	JSObject.global.browserClockFixtureStage = .string("waiting")
	do { try await clock.sleep(for: .milliseconds(10)) } catch {
		throw JSException(message: "Browser clock sleep failed")
	}
	JSObject.global.browserClockFixtureStage = .string("complete")
	let elapsed = start.duration(to: clock.now).components
	return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1_000_000_000_000_000
}
