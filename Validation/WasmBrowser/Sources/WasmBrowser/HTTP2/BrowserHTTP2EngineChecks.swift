// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import NIOCore
import NIOHPACK
import NIOHTTP2
import Synchronization

private final class FrameCollector: ChannelInboundHandler {
	typealias InboundIn = HTTP2Frame
	let frames = Mutex<[HTTP2Frame]>([])

	func channelRead(context: ChannelHandlerContext, data: NIOAny) {
		let frame = unwrapInboundIn(data)
		frames.withLock { $0.append(frame) }
	}
}

enum BrowserHTTP2EngineError: Error { case failed }

// Exercise actual NIOHTTP2/HPACK over seven-byte fragments without blocking waits.
enum BrowserHTTP2EngineChecks {
	static func run() throws(BrowserHTTP2EngineError) {
		do {
			try BrowserControlFlowChecks.run()
			let loop = BrowserEventLoop(clock: ContinuousClock())
			defer { loop.shutdown() }
			let client = BrowserByteChannel(loop: loop)
			let server = BrowserByteChannel(loop: loop)
			defer { client.stop(); server.stop() }
			let requests = FrameCollector()
			let responses = FrameCollector()
			try client.pipeline.syncOperations.addHandlers(NIOHTTP2Handler(mode: .client), responses)
			try server.pipeline.syncOperations.addHandlers(NIOHTTP2Handler(mode: .server), requests)
			client.activate()
			server.activate()
			let headers = HPACKHeaders([
				(":method", "GET"), (":scheme", "https"), (":authority", "fixture.invalid"), (":path", "/"),
			])
			let sent: EventLoopFuture<Void> = client.writeAndFlush(
				HTTP2Frame(streamID: 1, payload: .headers(.init(headers: headers, endStream: true)))
			)
			let completion = Mutex(false)
			sent.whenSuccess { completion.withLock { $0 = true } }
			try pump(client, server)
			guard completion.withLock({ $0 }),
				requests.frames.withLock({ frames in
					frames.contains { frame in
						if case .headers(let payload) = frame.payload {
							return frame.streamID == 1 && payload.endStream && payload.headers == headers
						}
						return false
					}
				})
			else { throw BrowserHTTP2EngineError.failed }
			let headersBack = HPACKHeaders([(":status", "204")])
			server.writeAndFlush(
				HTTP2Frame(streamID: 1, payload: .headers(.init(headers: headersBack, endStream: true))),
				promise: nil
			)
			try pump(client, server)
			guard
				responses.frames.withLock({ frames in
					frames.contains { frame in
						if case .headers(let payload) = frame.payload {
							return frame.streamID == 1 && payload.endStream && payload.headers == headersBack
						}
						return false
					}
				})
			else { throw BrowserHTTP2EngineError.failed }
			print("PASS: actual NIOHTTP2/HPACK request and response over BrowserByteChannel")
		} catch {
			print("HTTP2 consumer failed: \(error)")
			throw .failed
		}
	}

	private static func pump(
		_ client: BrowserByteChannel<ContinuousClock>,
		_ server: BrowserByteChannel<ContinuousClock>
	) throws(BrowserHTTP2EngineError) {
		do {
			for _ in 0..<100 {
				var moved = false
				for (source, destination) in [(client, server), (server, client)] {
					while let write = source.takeOutbound() {
						var bytes = write.bytes
						while let part = bytes.readSlice(length: min(7, bytes.readableBytes)), part.readableBytes > 0 {
							try destination.receive(part)
						}
						source.completeOutbound(write)
						moved = true
					}
				}
				guard client.loop.run() else { throw BrowserHTTP2EngineError.failed }
				try client.checkError()
				try server.checkError()
				if !moved { return }
			}
			throw BrowserHTTP2EngineError.failed
		} catch {
			throw .failed
		}
	}
}
