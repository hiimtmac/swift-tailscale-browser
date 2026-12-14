// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import NIOCore
import Synchronization
import Transport

// Consumer contracts corresponding to NIO's no-flush, active/close ordering and
// buffered-byte checks, plus browser write ownership, limits and injected time.
@JS @MainActor
func runBrowserChannelChecks() async throws(JSException) -> Int {
	do {
		let clock = BrowserManualClock()
		let loop = BrowserEventLoop(clock: clock, baseline: .uptimeNanoseconds(100))
		defer { loop.shutdown() }
		let order = Mutex<[Int]>([])
		loop.execute {
			order.withLock { $0.append(1) }
			loop.execute { order.withLock { $0.append(3) } }
		}
		loop.execute { order.withLock { $0.append(2) } }
		let timer = loop.scheduleTask(in: .nanoseconds(5)) { order.withLock { $0.append(4) } }
		let cancelled = loop.scheduleTask(in: .nanoseconds(1)) { order.withLock { $0.append(99) } }
		cancelled.cancel()
		try requireBrowserFixture(loop.run() && order.withLock { $0 } == [1, 2, 3], "Browser event-loop FIFO")
		await clock.advance(by: .nanoseconds(4))
		try requireBrowserFixture(loop.run() && order.withLock { $0 } == [1, 2, 3], "Browser timer fired early")
		await clock.advance(by: .nanoseconds(1))
		try requireBrowserFixture(loop.run() && order.withLock { $0 } == [1, 2, 3, 4], "Browser timer deadline")
		try requireBrowserFixture(loop.now == .uptimeNanoseconds(105), "Injected clock lost NIO uptime baseline")
		try await timer.futureResult.get()
		let failed = Mutex(false)
		cancelled.futureResult.whenFailure { _ in failed.withLock { $0 = true } }
		try requireBrowserFixture(failed.withLock { $0 }, "Cancelled timer succeeded")

		let destination = try SocketAddress(ipAddress: "100.64.0.2", port: 443)
		let channel = BrowserByteChannel(
			loop: loop,
			remoteAddress: destination,
			maximumBufferedBytes: 8,
			highWaterBytes: 4
		)
		try requireBrowserFixture(
			channel.remoteAddress == destination && channel.remoteAddress0() == destination,
			"Remote endpoint metadata lost"
		)
		defer { channel.stop() }
		let observer = BrowserByteCollector()
		try channel.pipeline.syncOperations.addHandler(observer)
		channel.activate()
		try requireBrowserFixture(channel.isActive, "Browser channel did not activate")
		let completed = Mutex(0)
		var original = ByteBuffer(bytes: [1, 2, 3, 4])
		let sent: EventLoopFuture<Void> = channel.write(original)
		sent.whenSuccess { completed.withLock { $0 += 1 } }
		original.setInteger(UInt8(99), at: 0)
		try requireBrowserFixture(channel.takeOutbound() == nil && channel.queuedBytes == 4, "Unflushed write escaped")
		try requireBrowserFixture(
			!channel.isWritable && completed.withLock { $0 } == 0,
			"Write completed before transport"
		)
		channel.flush()
		guard let outbound = channel.takeOutbound() else { throw JSException(message: "Missing flushed write") }
		try requireBrowserFixture(
			Array(outbound.bytes.readableBytesView) == [1, 2, 3, 4],
			"Queued write aliases caller mutation"
		)
		try requireBrowserFixture(
			channel.takeOutbound() == nil && channel.queuedBytes == 4,
			"In-flight write accounting"
		)
		let other = BrowserByteChannel(loop: loop)
		other.activate()
		other.writeAndFlush(ByteBuffer(bytes: [9]), promise: nil)
		guard let unrelated = other.takeOutbound() else { throw JSException(message: "Missing other-channel write") }
		channel.completeOutbound(unrelated)
		try requireBrowserFixture(
			channel.queuedBytes == 4 && completed.withLock { $0 } == 0,
			"Cross-channel completion accepted"
		)
		other.completeOutbound(unrelated)
		other.stop()
		channel.completeOutbound(outbound)
		try await sent.get()
		try requireBrowserFixture(
			completed.withLock { $0 } == 1 && channel.queuedBytes == 0,
			"Transport completion lost"
		)
		try requireBrowserFixture(
			observer.writable.withLock { $0 } == [false, true],
			"Writability did not follow queued bytes"
		)
		try channel.receive(ByteBuffer(bytes: [5, 6]))
		try requireBrowserFixture(
			observer.inbound.withLock { $0 } == [ByteBuffer(bytes: [5, 6])],
			"Inbound bytes changed"
		)

		// Promise callbacks can synchronously reenter the channel without a lock held.
		let reentry: EventLoopFuture<Void> = channel.writeAndFlush(ByteBuffer(bytes: [7]))
		reentry.whenSuccess { channel.writeAndFlush(ByteBuffer(bytes: [8]), promise: nil) }
		guard let first = channel.takeOutbound() else { throw JSException(message: "Missing first reentrant write") }
		channel.completeOutbound(first)
		guard let second = channel.takeOutbound() else { throw JSException(message: "Missing reentrant write") }
		try requireBrowserFixture(Array(second.bytes.readableBytesView) == [8], "Reentrant write order")
		channel.completeOutbound(second)

		let closing = BrowserByteChannel(loop: loop)
		let failures = Mutex(0)
		let pending: EventLoopFuture<Void> = closing.writeAndFlush(ByteBuffer(bytes: [1]))
		pending.whenFailure { _ in failures.withLock { $0 += 1 } }
		_ = closing.takeOutbound()
		let unflushed: EventLoopFuture<Void> = closing.write(ByteBuffer(bytes: [2]))
		unflushed.whenFailure { _ in failures.withLock { $0 += 1 } }
		closing.activate()
		let closed = Mutex(false)
		closing.closeFuture.whenSuccess { closed.withLock { $0 = true } }
		closing.close(promise: nil)
		try requireBrowserFixture(
			!closing.isActive && failures.withLock { $0 } == 2,
			"Close did not fail all queued/in-flight writes"
		)
		try requireBrowserFixture(!closed.withLock { $0 }, "Close finished before deferred handler cleanup")
		try requireBrowserFixture(
			loop.run() && closed.withLock { $0 } && closing.queuedBytes == 0,
			"Close cleanup incomplete"
		)
		for operation in [
			closing.getOption(ChannelOptions.autoRead).map { _ in () },
			closing.setOption(ChannelOptions.autoRead, value: true),
		] {
			let denied = Mutex(false)
			operation.whenFailure { error in denied.withLock { $0 = error as? BrowserChannelError == .closed } }
			try requireBrowserFixture(denied.withLock { $0 }, "Closed channel accepted option access")
		}
		closing.stop()

		for byCount in [false, true] {
			let limited = BrowserByteChannel(loop: loop, maximumBufferedBytes: 2, highWaterBytes: 2, maximumWrites: 2)
			defer { limited.stop() }
			limited.activate()
			let limit = Mutex(false)
			if byCount {
				limited.write(ByteBuffer(), promise: nil)
				limited.write(ByteBuffer(), promise: nil)
			}
			let overflow: EventLoopFuture<Void> = limited.write(ByteBuffer(bytes: byCount ? [] : [1, 2, 3]))
			overflow.whenFailure { error in
				limit.withLock { $0 = error as? BrowserChannelError == .bufferLimit }
			}
			try requireBrowserFixture(
				limit.withLock { $0 } && !limited.isActive && limited.queuedBytes == 0,
				"Write limit did not close channel"
			)
		}

		// The write count bounds writability as well as admission: a writer that
		// stops when the channel is unwritable never meets the hard count limit.
		let counted = BrowserByteChannel(loop: loop, maximumBufferedBytes: 64, highWaterBytes: 64, maximumWrites: 2)
		defer { counted.stop() }
		counted.activate()
		counted.write(ByteBuffer(bytes: [1]), promise: nil)
		try requireBrowserFixture(counted.isWritable, "One write of two made the channel unwritable")
		counted.writeAndFlush(ByteBuffer(bytes: [2]), promise: nil)
		try requireBrowserFixture(!counted.isWritable && counted.isActive, "Count saturation left the channel writable")
		// The write being sent still counts until the transport completes it.
		guard let sending = counted.takeOutbound() else { throw JSException(message: "No flushed write to send") }
		try requireBrowserFixture(!counted.isWritable, "An in-flight write was not counted")
		counted.completeOutbound(sending)
		try requireBrowserFixture(counted.isWritable && counted.isActive, "Completion did not restore writability")

		let abandoned = loop.scheduleTask(in: .hours(1)) { 1 }
		let shutdown = Mutex(false)
		abandoned.futureResult.whenFailure { _ in shutdown.withLock { $0 = true } }
		channel.stop()
		loop.shutdown()
		try requireBrowserFixture(shutdown.withLock { $0 }, "Loop shutdown leaked scheduled work")
		let afterShutdown = loop.scheduleTask(in: .nanoseconds(0)) { 2 }
		let rejected = Mutex(false)
		afterShutdown.futureResult.whenFailure { _ in rejected.withLock { $0 = true } }
		try requireBrowserFixture(rejected.withLock { $0 }, "Closed loop accepted work")
		try await BrowserLoopDriverChecks.run()
		return 7
	} catch {
		throw JSException(message: "Browser channel check failed: \(error)")
	}
}
