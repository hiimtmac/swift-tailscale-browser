// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import Transport
#if BROWSER_HTTP2_PROBE
	import JavaScriptKit
	import Keys
	import Serialization
	import SerializationJSON
	import NIOCore
	import NIOHPACK
	import NIOHTTP2
	import Noise
	import Synchronization

	private final class BrowserControlResponse: ChannelInboundHandler {
		typealias InboundIn = HTTP2Frame

		struct State {
			var status: String?
			var bodyBytes = 0
			var ended = false
			var invalid = false
		}

		let state = Mutex(State())

		func channelRead(context: ChannelHandlerContext, data: NIOAny) {
			let frame = unwrapInboundIn(data)
			guard frame.streamID == 1 else { return }
			state.withLock { state in
				if state.ended { state.invalid = true }
				switch frame.payload {
				case .headers(let payload):
					if let status = payload.headers.first(name: ":status") {
						if state.status != nil { state.invalid = true }
						state.status = status
					}
					state.ended = payload.endStream
				case .data(let payload):
					state.bodyBytes += payload.data.readableBytes
					if state.bodyBytes > 65_536 { state.invalid = true }
					state.ended = payload.endStream
				case .rstStream:
					state.invalid = true
				default:
					break
				}
			}
		}
	}

	// Harmless unauthenticated GET, not enrollment. Exact native Noise record and
	// early-JSON handlers precede the actual HTTP2/HPACK engine in this pipeline.
	@JS @MainActor
	func runBrowserHTTP2() async throws(JSException) -> Int {
		do {
			let json = try await BrowserHost.transport.fetchText("https://controlplane.tailscale.com/key?v=130")
			let response = try JSONDeserializer().deserialize(BrowserControlKey.self, from: json.utf8Span)
			let identity = try await loadBrowserIdentity()
			let handshake = try ControlNoiseHandshake(
				machineKey: identity.node.machineKeys.privateKey,
				controlKey: MachinePublicKey(text: response.publicKey),
				version: 130
			)
			let socket = try await BrowserHost.transport.openControl(
				url: BrowserControlServer(BrowserConfiguration.hostedControlURL)!.socketURL,
				handshake: ControlHandshakeHeader.encode(handshake.initiation)
			)
			defer { BrowserHost.transport.release(socket) }
			let answer = try await browserFixtureReadExactly(socket, count: 51)
			let session = try handshake.finish(response: answer.span, machineKey: identity.node.machineKeys.privateKey)
			let noise = session.withDirectionalKeys { tx, rx, _ in
				ControlNoiseHandler(tx: .init(cipher: tx), rx: .init(cipher: rx))
			}
			let loop = BrowserEventLoop(clock: ContinuousClock())
			defer { loop.shutdown() }
			let channel = BrowserByteChannel(loop: loop)
			defer { channel.stop() }
			let result = BrowserControlResponse()
			var configuration = NIOHTTP2Handler.ConnectionConfiguration()
			configuration.initialSettings.append(HTTP2Setting(parameter: .enablePush, value: 0))
			try channel.pipeline.syncOperations.addHandlers(
				noise,
				NIOHTTP2Handler(mode: .client, connectionConfiguration: configuration),
				result
			)
			channel.activate()
			let request: EventLoopFuture<Void> = channel.writeAndFlush(
				HTTP2Frame(
					streamID: 1,
					payload: .headers(
						.init(
							headers: HPACKHeaders([
								(":method", "GET"), (":scheme", "https"),
								(":authority", "controlplane.tailscale.com"), (":path", "/"),
							]),
							endStream: true
						)
					)
				)
			)
			try await channel.flushToBrowserSocket(socket)
			try await request.get()
			for _ in 0..<512 {
				let count = try await channel.readFromBrowserSocket(socket, maximum: 4096)
				try requireBrowserFixture(count > 0, "Control HTTP2 response truncated")
				try await channel.flushToBrowserSocket(socket)
				let snapshot = result.state.withLock { $0 }
				try requireBrowserFixture(!snapshot.invalid, "Invalid/bounded control HTTP2 response")
				if snapshot.ended {
					guard let text = snapshot.status, text.utf8.count == 3,
						let status = Int(text), (200...599).contains(status)
					else { throw JSException(message: "Invalid control HTTP2 status") }
					return status
				}
			}
			throw JSException(message: "Control HTTP2 response exceeded read limit")
		} catch {
			throw JSException(message: "Browser control HTTP2 failed: \(error)")
		}
	}

	@JS @MainActor
	func runBrowserControlFlow() async throws(JSException) -> Int {
		do { try BrowserHTTP2EngineChecks.run(); return 1 } catch {
			throw JSException(message: "Browser HTTP2 receive flow control failed")
		}
	}
#endif
