// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import Netstack
import NIOCore
import NIOSSL
import Synchronization
import Transport

// A bounded fixture driver: one request/response on one userspace TCP stream.
// Handshake and application bytes are driven at IO boundaries; general idle
// wakeups and concurrent application writes belong to the session owner.
@MainActor
final class BrowserTLSStream {
	private let server: Bool
	private var readBytes = 0
	private let loop = BrowserEventLoop(clock: ContinuousClock())
	private let channel: BrowserByteChannel<ContinuousClock>
	private let collector = TLSCollector()

	init(server: Bool) throws(any Error) {
		self.server = server
		let destination = try SocketAddress(ipAddress: "100.64.0.2", port: 443)
		channel = BrowserByteChannel(loop: loop, remoteAddress: server ? nil : destination)
		do {
			let root = try NIOSSLCertificate(bytes: Array(TLSFixture.certificate.utf8), format: .pem)
			if server {
				let key = try NIOSSLPrivateKey(bytes: Array(TLSFixture.privateKey.utf8), format: .pem)
				var configuration = TLSConfiguration.makeServerConfiguration(
					certificateChain: [.certificate(root)],
					privateKey: .privateKey(key)
				)
				configuration.applicationProtocols = ["http/1.1"]
				try channel.pipeline.syncOperations.addHandlers(
					NIOSSLServerHandler(context: NIOSSLContext(configuration: configuration)),
					collector
				)
			} else {
				var configuration = TLSConfiguration.makeClientConfiguration()
				configuration.trustRoots = .certificates([root])
				configuration.applicationProtocols = ["http/1.1"]
				try channel.pipeline.syncOperations.addHandlers(
					NIOSSLClientHandler(
						context: NIOSSLContext(configuration: configuration),
						serverHostname: "counter.test"
					),
					collector
				)
			}
			channel.activate()
		} catch {
			channel.stop()
			loop.shutdown()
			throw error
		}
	}

	static func serve(
		request: [UInt8],
		response: [UInt8],
		sender: TCPStreamSender,
		receiver: TCPStreamReceiver
	) async throws(any Error) {
		let tls = try BrowserTLSStream(server: true)
		defer { tls.stop() }
		tls.mark("handshake")
		try await tls.handshake(sender: sender, receiver: receiver)
		tls.mark("application")
		try await tls.receive(request, sender: sender, receiver: receiver)
		try await tls.send(response, via: sender)
		tls.mark("response sent")
		try await sender.finishSending()
	}

	static func fetch(
		request: [UInt8],
		response: [UInt8],
		sender: TCPStreamSender,
		receiver: TCPStreamReceiver
	) async throws(any Error) {
		let tls = try BrowserTLSStream(server: false)
		defer { tls.stop() }
		tls.mark("handshake")
		try await tls.handshake(sender: sender, receiver: receiver)
		tls.mark("application")
		try await tls.send(request, via: sender)
		try await tls.receive(response, sender: sender, receiver: receiver)
		tls.mark("response received")
	}

	func stop() { channel.stop(); loop.shutdown() }

	func handshake(sender: TCPStreamSender, receiver: TCPStreamReceiver) async throws(any Error) {
		try await flush(sender)
		for _ in 0..<4096 {
			if collector.state.withLock({ $0.handshakes == 1 && $0.protocolName == "http/1.1" }) { return }
			try await read(receiver)
			try await flush(sender)
		}
		throw BrowserTLSProbeError.failed
	}

	func send(_ bytes: [UInt8], via sender: TCPStreamSender) async throws(any Error) {
		channel.writeAndFlush(ByteBuffer(bytes: bytes), promise: nil)
		try await flush(sender)
	}

	func receive(_ expected: [UInt8], sender: TCPStreamSender, receiver: TCPStreamReceiver) async throws(any Error) {
		for _ in 0..<4096 {
			let received = collector.state.withLock { $0.bytes }
			guard received.count <= expected.count else { throw BrowserTLSProbeError.failed }
			if received.count == expected.count {
				guard received == expected else { throw BrowserTLSProbeError.failed }
				return
			}
			try await read(receiver)
			try await flush(sender)
		}
		throw BrowserTLSProbeError.failed
	}

	private func flush(_ sender: TCPStreamSender) async throws(any Error) {
		guard loop.run() else { throw BrowserTLSProbeError.failed }
		while let write = channel.takeOutbound() {
			let bytes = Array(write.bytes.readableBytesView)
			var offset = 0
			while offset < bytes.count { offset += try await sender.send(bytes, from: offset) }
			channel.completeOutbound(write)
			guard loop.run() else { throw BrowserTLSProbeError.failed }
		}
		try channel.checkError()
	}

	private func mark(_ stage: String) {
		let value = JSValue.string("\(stage); encrypted read bytes=\(readBytes)")
		if server {
			JSObject.global.browserTLSFixtureServer = value
		} else {
			JSObject.global.browserTLSFixtureClient = value
		}
	}

	private func read(_ receiver: TCPStreamReceiver) async throws(any Error) {
		mark("waiting for TCP bytes")
		guard let bytes = try await receiver.receiveBytes(maximumLength: 97) else { throw BrowserTLSProbeError.failed }
		readBytes += bytes.count
		try channel.receive(ByteBuffer(bytes: bytes))
		mark("TCP bytes processed")
		guard loop.run() else { throw BrowserTLSProbeError.failed }
		try channel.checkError()
	}
}
