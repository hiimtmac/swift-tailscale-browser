// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import NIOCore
import NIOHPACK
import NIOHTTP2
import Synchronization

private final class BrowserCreditCollector: ChannelInboundHandler {
	typealias InboundIn = HTTP2Frame
	let credits = Mutex<[HTTP2StreamID: Int]>([:])

	func channelRead(context: ChannelHandlerContext, data: NIOAny) {
		let frame = unwrapInboundIn(data)
		if case .windowUpdate(let count) = frame.payload {
			credits.withLock { $0[frame.streamID, default: 0] += count }
		}
	}
}

enum BrowserControlFlowError: Error { case failed }

// Exercise the actual HTTP2 connection windows, rather than only the response
// collector's counters. A single write exceeds the initial 65,535-byte window;
// repeated consumption must keep a multi-megabyte map stream moving.
enum BrowserControlFlowChecks {
	static func run() throws(any Error) {
		try paddedEndStream()
		try auxiliaryStream()
		let loop = BrowserEventLoop(clock: ContinuousClock())
		defer { loop.shutdown() }
		let client = BrowserByteChannel(loop: loop), server = BrowserByteChannel(loop: loop)
		defer { client.stop(); server.stop() }
		let response = BrowserEnrollmentResponse(), requests = BrowserCreditCollector()
		try client.pipeline.syncOperations.addHandlers(NIOHTTP2Handler(mode: .client), response)
		try server.pipeline.syncOperations.addHandlers(NIOHTTP2Handler(mode: .server), requests)
		client.activate(); server.activate()
		client.writeAndFlush(
			HTTP2Frame(
				streamID: 1,
				payload: .headers(
					.init(
						headers: HPACKHeaders([
							(":method", "POST"), (":scheme", "https"), (":authority", "counter.test"),
							(":path", "/machine/map"),
						]),
						endStream: true
					)
				)
			),
			promise: nil
		)
		try pump(client, server)
		server.writeAndFlush(
			HTTP2Frame(streamID: 1, payload: .headers(.init(headers: HPACKHeaders([(":status", "200")])))),
			promise: nil
		)
		try pump(client, server)
		var total = 0
		for block in 0..<16 {
			let bytes = [UInt8](repeating: UInt8(block), count: 131_072)
			server.writeAndFlush(
				HTTP2Frame(
					streamID: 1,
					payload: .data(.init(data: .byteBuffer(ByteBuffer(bytes: bytes)), endStream: block == 15))
				),
				promise: nil
			)
			try pump(client, server)
			if block == 0 {
				guard response.state.withLock({ $0.primary.body.readableBytes == 65_535 }) else {
					throw BrowserControlFlowError.failed
				}
			}
			var received: [UInt8] = []
			for _ in 0..<16 {
				let part = response.take(channel: client)
				guard !part.invalid, part.status == 200 else { throw BrowserControlFlowError.failed }
				received += part.body.readableBytesView
				guard received.count <= bytes.count else { throw BrowserControlFlowError.failed }
				try pump(client, server)
				if received.count == bytes.count { break }
			}
			guard received == bytes else { throw BrowserControlFlowError.failed }
			total += received.count
		}
		let final = response.take(channel: client)
		try pump(client, server)
		guard final.ended, final.credit == 0, final.body.readableBytes == 0,
			requests.credits.withLock({ $0[.rootStream] == total && ($0[1] ?? 0) > 65_535 })
		else { throw BrowserControlFlowError.failed }
		print("PASS: 2 MiB control stream, exhausted/replenished HTTP2 windows, exact bytes and END_STREAM")
	}

	private static func paddedEndStream() throws(any Error) {
		let loop = BrowserEventLoop(clock: ContinuousClock())
		defer { loop.shutdown() }
		let client = BrowserByteChannel(loop: loop), server = BrowserByteChannel(loop: loop)
		defer { client.stop(); server.stop() }
		let response = BrowserEnrollmentResponse(), requests = BrowserCreditCollector()
		try client.pipeline.syncOperations.addHandlers(NIOHTTP2Handler(mode: .client), response)
		try server.pipeline.syncOperations.addHandlers(NIOHTTP2Handler(mode: .server), requests)
		client.activate(); server.activate()
		client.writeAndFlush(
			HTTP2Frame(
				streamID: 1,
				payload: .headers(
					.init(
						headers: HPACKHeaders([
							(":method", "GET"), (":scheme", "https"), (":authority", "counter.test"), (":path", "/"),
						]),
						endStream: true
					)
				)
			),
			promise: nil
		)
		try pump(client, server)
		server.writeAndFlush(
			HTTP2Frame(streamID: 1, payload: .headers(.init(headers: HPACKHeaders([(":status", "200")])))),
			promise: nil
		)
		try pump(client, server)
		// NIO's encoder cannot send padded DATA. Supply the RFC 9113 wire frame
		// below its encoder: 11 payload bytes, PADDED | END_STREAM, stream 1,
		// pad length 7, three application bytes and seven padding bytes.
		server.write0(
			NIOAny(
				ByteBuffer(bytes: [
					0, 0, 11, 0, 9, 0, 0, 0, 1, 7, 1, 2, 3, 0, 0, 0, 0, 0, 0, 0,
				])
			),
			promise: nil
		)
		server.flush0()
		try pump(client, server)
		let result = response.take(channel: client)
		try pump(client, server)
		guard !result.invalid, result.ended, Array(result.body.readableBytesView) == [1, 2, 3],
			requests.credits.withLock({ $0[.rootStream] == 11 && $0[1] == nil })
		else { throw BrowserControlFlowError.failed }
	}

	/// P6: an announcement on its own stream is answered while the map stream
	/// keeps delivering data; neither stream's bytes or credit leak into the other.
	private static func auxiliaryStream() throws(any Error) {
		let loop = BrowserEventLoop(clock: ContinuousClock())
		defer { loop.shutdown() }
		let client = BrowserByteChannel(loop: loop), server = BrowserByteChannel(loop: loop)
		defer { client.stop(); server.stop() }
		let response = BrowserEnrollmentResponse(), requests = BrowserCreditCollector()
		try client.pipeline.syncOperations.addHandlers(NIOHTTP2Handler(mode: .client), response)
		try server.pipeline.syncOperations.addHandlers(NIOHTTP2Handler(mode: .server), requests)
		client.activate(); server.activate()
		func post(_ id: HTTP2StreamID) {
			client.writeAndFlush(
				HTTP2Frame(
					streamID: id,
					payload: .headers(
						.init(
							headers: HPACKHeaders([
								(":method", "POST"), (":scheme", "https"), (":authority", "counter.test"),
								(":path", "/machine/map"),
							]),
							endStream: true
						)
					)
				),
				promise: nil
			)
		}
		func data(_ id: HTTP2StreamID, _ bytes: [UInt8], end: Bool) {
			server.writeAndFlush(
				HTTP2Frame(
					streamID: id,
					payload: .data(.init(data: .byteBuffer(ByteBuffer(bytes: bytes)), endStream: end))
				),
				promise: nil
			)
		}
		let map = response.beginPrimary()
		post(map)
		try pump(client, server)
		server.writeAndFlush(
			HTTP2Frame(streamID: map, payload: .headers(.init(headers: HPACKHeaders([(":status", "200")])))),
			promise: nil
		)
		data(map, [1, 2, 3], end: false)
		try pump(client, server)
		let announcement = response.beginAuxiliary()
		guard announcement == 3 else { throw BrowserControlFlowError.failed }
		post(announcement)
		try pump(client, server)
		// The map stream keeps going while the announcement is answered.
		data(map, [4, 5], end: false)
		server.writeAndFlush(
			HTTP2Frame(
				streamID: announcement,
				payload: .headers(.init(headers: HPACKHeaders([(":status", "200")])))
			),
			promise: nil
		)
		data(announcement, [9], end: true)
		data(map, [6], end: false)
		try pump(client, server)
		guard let answered = response.takeAuxiliary(channel: client), !answered.invalid, answered.ended,
			answered.status == 200, Array(answered.body.readableBytesView) == [9]
		else { throw BrowserControlFlowError.failed }
		// An ended auxiliary response is forgotten.
		guard response.takeAuxiliary(channel: client) == nil else { throw BrowserControlFlowError.failed }
		let stream = response.take(channel: client)
		try pump(client, server)
		guard !stream.invalid, !stream.ended, stream.status == 200,
			Array(stream.body.readableBytesView) == [1, 2, 3, 4, 5, 6],
			// Connection credit covers both streams; only the open map stream gets stream credit.
			requests.credits.withLock({ $0[.rootStream] == 7 && $0[map] == 6 && $0[announcement] == nil })
		else { throw BrowserControlFlowError.failed }
		print("PASS: auxiliary control stream answered beside an open map stream, with separate bytes and credit")
	}

	private static func pump(
		_ client: BrowserByteChannel<ContinuousClock>,
		_ server: BrowserByteChannel<ContinuousClock>
	) throws(any Error) {
		for _ in 0..<100 {
			var moved = false
			for (source, destination) in [(client, server), (server, client)] {
				while let write = source.takeOutbound() {
					var bytes = write.bytes
					while bytes.readableBytes > 0 {
						try destination.receive(bytes.readSlice(length: min(4096, bytes.readableBytes))!)
					}
					source.completeOutbound(write)
					moved = true
				}
			}
			guard client.loop.run() else { throw BrowserControlFlowError.failed }
			try client.checkError(); try server.checkError()
			if !moved { return }
		}
		throw BrowserControlFlowError.failed
	}
}
