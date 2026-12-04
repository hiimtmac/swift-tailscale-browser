// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import NIOCore
import NIOSSL
import NIOTLS
import Synchronization

final class TLSCollector: ChannelInboundHandler {
	typealias InboundIn = ByteBuffer
	struct State {
		var bytes: [UInt8] = []
		var handshakes = 0
		var protocolName: String?
		var error: any Error?
	}
	let state = Mutex(State())

	func channelRead(context: ChannelHandlerContext, data: NIOAny) {
		let bytes = unwrapInboundIn(data)
		let accepted = state.withLock { state in
			guard bytes.readableBytes <= 65_536 - state.bytes.count else { return false }
			state.bytes += bytes.readableBytesView
			return true
		}
		if !accepted { context.fireErrorCaught(BrowserChannelError.bufferLimit) }
	}

	func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
		if let tls = event as? TLSUserEvent, case .handshakeCompleted(let protocolName) = tls {
			state.withLock {
				$0.handshakes += 1; $0.protocolName = protocolName
			}
		}
		context.fireUserInboundEventTriggered(event)
	}

	func errorCaught(context: ChannelHandlerContext, error: any Error) {
		state.withLock { if $0.error == nil { $0.error = error } }
		context.fireErrorCaught(error)
	}
}

enum BrowserTLSProbeError: Error { case failed }

// Mirrors the native TLSHandshakeProbe using the actual browser byte channel,
// rather than EmbeddedChannel's unsupported synchronous future.wait().
enum BrowserTLSChecks {
	static func run() throws(BrowserTLSProbeError) -> Int {
		do {
			try exchange(hostname: "counter.test", trusted: true, fragment: 7)
			try exchange(hostname: "counter.test", trusted: true, fragment: 97)
			try exchange(hostname: "wrong.test", trusted: true, fragment: 7)
			try exchange(hostname: "counter.test", trusted: false, fragment: 7)
			print(
				"PASS: TLS handshake, ALPN, fragmented bidirectional HTTP, wrong-name and untrusted-root rejection in ordinary WASI"
			)
			return 4
		} catch {
			print("TLS consumer failed: \(error)")
			throw .failed
		}
	}

	private static func exchange(hostname: String, trusted: Bool, fragment: Int) throws(any Error) {
		let loop = BrowserEventLoop(clock: ContinuousClock())
		defer { loop.shutdown() }
		let destination = try SocketAddress(ipAddress: "100.64.0.2", port: 443)
		let client = BrowserByteChannel(loop: loop, remoteAddress: destination)
		let server = BrowserByteChannel(loop: loop)
		defer { client.stop(); server.stop() }
		let root = try NIOSSLCertificate(bytes: Array(TLSFixture.certificate.utf8), format: .pem)
		let key = try NIOSSLPrivateKey(bytes: Array(TLSFixture.privateKey.utf8), format: .pem)
		var clientConfiguration = TLSConfiguration.makeClientConfiguration()
		clientConfiguration.trustRoots = .certificates(trusted ? [root] : [])
		clientConfiguration.applicationProtocols = ["http/1.1"]
		var serverConfiguration = TLSConfiguration.makeServerConfiguration(
			certificateChain: [.certificate(root)],
			privateKey: .privateKey(key)
		)
		serverConfiguration.applicationProtocols = ["http/1.1"]
		let clientTLS = try NIOSSLClientHandler(
			context: NIOSSLContext(configuration: clientConfiguration),
			serverHostname: hostname
		)
		let serverTLS = try NIOSSLServerHandler(context: NIOSSLContext(configuration: serverConfiguration))
		let clientBytes = TLSCollector(), serverBytes = TLSCollector()
		try client.pipeline.syncOperations.addHandlers(clientTLS, clientBytes)
		try server.pipeline.syncOperations.addHandlers(serverTLS, serverBytes)
		server.activate()
		client.activate()
		try pump(client, server, fragment: fragment)
		if !trusted || hostname != "counter.test" {
			let error = clientBytes.state.withLock { $0.error }
			if !trusted {
				guard let ssl = error as? NIOSSLError, case .handshakeFailed = ssl else {
					throw BrowserTLSProbeError.failed
				}
			} else {
				guard let ssl = error as? NIOSSLExtraError, ssl == .failedToValidateHostname else {
					throw BrowserTLSProbeError.failed
				}
			}
			guard clientBytes.state.withLock({ $0.bytes.isEmpty && $0.handshakes == 0 }),
				serverBytes.state.withLock({ $0.bytes.isEmpty })
			else { throw BrowserTLSProbeError.failed }
			return
		}
		for collector in [clientBytes, serverBytes] {
			guard collector.state.withLock({ $0.error == nil && $0.handshakes == 1 && $0.protocolName == "http/1.1" })
			else {
				print(
					"TLS handshake state: \(collector.state.withLock { $0.handshakes }), ALPN: \(collector.state.withLock { $0.protocolName } ?? "none"), error: \(String(describing: collector.state.withLock { $0.error }))"
				)
				throw BrowserTLSProbeError.failed
			}
		}
		guard clientTLS.peerCertificate == root else { throw BrowserTLSProbeError.failed }
		let request = "POST /api/count HTTP/1.1\r\nHost: counter.test\r\nContent-Length: 0\r\n\r\n"
		let response = "HTTP/1.1 200 OK\r\nContent-Length: 11\r\n\r\n{\"count\":1}"
		client.writeAndFlush(ByteBuffer(string: request), promise: nil)
		try pump(client, server, fragment: fragment)
		guard serverBytes.state.withLock({ $0.bytes == Array(request.utf8) }) else { throw BrowserTLSProbeError.failed }
		server.writeAndFlush(ByteBuffer(string: response), promise: nil)
		try pump(client, server, fragment: fragment)
		guard clientBytes.state.withLock({ $0.bytes == Array(response.utf8) }) else {
			throw BrowserTLSProbeError.failed
		}
		try client.checkError()
		try server.checkError()
	}

	private static func pump(
		_ client: BrowserByteChannel<ContinuousClock>,
		_ server: BrowserByteChannel<ContinuousClock>,
		fragment: Int
	) throws(any Error) {
		for _ in 0..<100 {
			var moved = false
			for (source, destination) in [(client, server), (server, client)] {
				while let write = source.takeOutbound() {
					var bytes = write.bytes
					while let part = bytes.readSlice(length: min(fragment, bytes.readableBytes)), part.readableBytes > 0
					{
						do { try destination.receive(part) } catch {
							// Expected TLS rejection is inspected at its originating
							// handler; do not substitute the channel's generic error.
							source.completeOutbound(write)
							return
						}
					}
					source.completeOutbound(write)
					moved = true
				}
			}
			guard client.loop.run() else { throw BrowserTLSProbeError.failed }
			if !moved { return }
		}
		throw BrowserTLSProbeError.failed
	}
}
