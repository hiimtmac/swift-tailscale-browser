// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import Serialization
import SerializationJSON
import NIOCore
import Synchronization
import Transport

// Public bootstrap only: no credentials, login, registration or client-info
// message. The control close below is an expected rejection, not authentication.
@JS @MainActor
func runBrowserProbe() async throws(JSException) -> Int {
	let json = try await BrowserHost.transport.fetchText("https://controlplane.tailscale.com/key?v=130")
	do {
		let response = try JSONDeserializer().deserialize(BrowserControlKey.self, from: json.utf8Span)
		let hex = response.publicKey.dropFirst(5).utf8
		try requireBrowserFixture(
			response.publicKey.hasPrefix("mkey:") && hex.count == 64
				&& hex.allSatisfy { (48...57).contains($0) || (97...102).contains($0) },
			"Invalid control public key"
		)
	} catch {
		throw JSException(message: String(describing: error))
	}

	do {
		let derp = try await BrowserHost.transport.open("wss://derp1f.tailscale.com/derp", subprotocol: "derp")
		defer { BrowserHost.transport.release(derp) }
		let header = try await browserFixtureReadExactly(derp, count: 5)
		try requireBrowserFixture(header == [1, 0, 0, 0, 40], "Invalid DERP greeting header")
		let body = try await browserFixtureReadExactly(derp, count: 40)
		try requireBrowserFixture(Array(body.prefix(8)) == [68, 69, 82, 80, 240, 159, 148, 145], "Invalid DERP magic")
		try requireBrowserFixture(body.dropFirst(8).contains { $0 != 0 }, "Empty DERP server key")
	}

	var rejected = false
	do throws(JSException) {
		let control = try await BrowserHost.transport.open(
			"wss://controlplane.tailscale.com/ts2021",
			subprotocol: "tailscale-control-protocol"
		)
		defer { BrowserHost.transport.release(control) }
		_ = try await BrowserHost.transport.read(control, maximum: 1)
	} catch {
		let message = error.thrownValue.object?["message"].string ?? ""
		rejected = message.contains("1008") && message.contains("missing Tailscale handshake parameter")
	}
	try requireBrowserFixture(rejected, "Expected rejection of control request without Noise handshake")

	let remaining = BrowserHost.transport.resourceCount
	try requireBrowserFixture(remaining == 0, "Browser socket handle leaked")
	return 3
}

// Loopback fixture only. Exercise typed binary data in both directions through
// Swift, including 64 KiB split across host messages and partial reads.
@JS @MainActor
func runBrowserEcho(_ url: String) async throws(JSException) -> Int {
	do {
		let loop = BrowserEventLoop(clock: ContinuousClock())
		defer { loop.shutdown() }
		for size in [1, 257, 65_536] {
			let socket = try await BrowserHost.transport.open(url, subprotocol: "fixture")
			defer { BrowserHost.transport.release(socket) }
			let channel = BrowserByteChannel(loop: loop)
			defer { channel.stop() }
			let collector = BrowserByteCollector()
			try channel.pipeline.syncOperations.addHandler(collector)
			channel.activate()
			let bytes = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31) }
			let sent: EventLoopFuture<Void> = channel.writeAndFlush(ByteBuffer(bytes: bytes))
			try await channel.flushToBrowserSocket(socket)
			try await sent.get()
			var offset = 0
			while offset < size {
				let count = try await channel.readFromBrowserSocket(socket, maximum: min(137, size - offset))
				try requireBrowserFixture(count > 0 && count <= min(137, size - offset), "Invalid echo read bound")
				let response = collector.inbound.withLock { $0.removeFirst() }
				let received = Array(response.readableBytesView)
				try requireBrowserFixture(received.count == count, "Browser channel dropped echo bytes")
				for index in received.indices {
					try requireBrowserFixture(
						received[index] == (bytes[offset + index] ^ 0x5a),
						"Browser binary echo mismatch"
					)
				}
				offset += received.count
			}
		}
		try await checkExactReads(url)
		let remaining = BrowserHost.transport.resourceCount
		try requireBrowserFixture(remaining == 0, "Browser echo handle leaked")
		return 4
	} catch {
		throw JSException(message: "Browser channel echo failed: \(error)")
	}
}

/// The fixture answers in 251-byte messages: exact reads of 300 bytes must join
/// two messages and split the second, leaving its tail for the next read.
@MainActor
private func checkExactReads(_ url: String) async throws(any Error) {
	let socket = try await BrowserHost.transport.open(url, subprotocol: "fixture")
	defer { BrowserHost.transport.release(socket) }
	let bytes = (0..<600).map { UInt8(truncatingIfNeeded: $0 &* 7) }
	try await BrowserHost.transport.write(socket, bytes: bytes)
	var received: [UInt8] = []
	for count in [300, 1, 299] {
		let part = try await browserFixtureReadExactly(socket, count: count)
		try requireBrowserFixture(part.count == count, "Exact browser read returned \(part.count) of \(count) bytes")
		received += part
	}
	try requireBrowserFixture(received == bytes.map { $0 ^ 0x5a }, "Exact browser reads reordered or lost bytes")
}

@JS @MainActor
func browserChecksResourceCount() async throws(JSException) -> Int {
	BrowserHost.transport.resourceCount
}
