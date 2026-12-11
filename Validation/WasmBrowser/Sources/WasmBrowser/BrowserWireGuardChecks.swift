// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import Keys
import NIOCore
import Transport
import Tunnel

enum BrowserWireGuardChecks {
	static func packets(_ bytes: [[UInt8]]) -> UniqueArray<Packet> {
		var result = UniqueArray<Packet>()
		for bytes in bytes { result.append(Packet(bytes.span)) }
		return result
	}

	static func snapshot(_ packet: borrowing Packet) -> [UInt8] {
		let bytes = packet.bytes
		return (0..<bytes.count).map { bytes[$0] }
	}

	static func wire(_ output: borrowing EndpointOutput) -> [[UInt8]] {
		(0..<output.toPeers.count).map { snapshot(output.toPeers[$0].packet) }
	}

	@MainActor
	static func delivered(_ output: borrowing EndpointOutput, expected: [UInt8]) throws(JSException) {
		try requireBrowserFixture(output.toLocal.count == 1, "WireGuard delivery count")
		try requireBrowserFixture(snapshot(output.toLocal[0].packet) == expected, "WireGuard payload mismatch")
	}

	@MainActor
	static func rejectTampered<C: Clock<Duration>>(
		_ wire: [[UInt8]],
		by endpoint: inout Tunnel::Endpoint<C>
	) throws(JSException) {
		try requireBrowserFixture(wire.count == 1 && !wire[0].isEmpty, "Expected transport data")
		var corrupt = wire
		corrupt[0][corrupt[0].count - 1] ^= 1
		let rejected = endpoint.receive(packets(corrupt), unixTime: .seconds(1_790_000_000))
		try requireBrowserFixture(rejected.toLocal.isEmpty, "WireGuard tampered packet accepted")
	}

	@MainActor
	static func relay(
		_ wire: [[UInt8]],
		sender: Int,
		receiver: Int,
		source: NodePublicKey,
		destination: NodePublicKey,
		pending: inout ByteBuffer
	) async throws(JSException) -> [[UInt8]] {
		do {
			var received: [[UInt8]] = []
			for bytes in wire {
				var frame = ByteBuffer()
				try PacketCodec.encode(to: destination, payload: bytes.span.bytes, into: &frame)
				try await BrowserDERPTransport.write(sender, frame)
				let payload = try await BrowserDERPTransport.receive(receiver, pending: &pending, from: source)
				try requireBrowserFixture(payload == bytes, "WireGuard relay changed ciphertext")
				received.append(payload)
			}
			return received
		} catch { throw JSException(message: "WireGuard relay transport failed") }
	}
}

// Port of EndpointTests.onePeer plus replay/tamper controls. The optional path
// carries the actual handshake and ciphertext over the public DERP WebSocket.
@JS @MainActor
func runBrowserWireGuard(_ live: Bool) async throws(JSException) -> Int {
	try await BrowserWireGuardChecks.roundTrips(live: live, hybrid: false)
}

// The same checks with tailscale/wireguard-go's hybrid ML-KEM-768 handshake
// (W10): its 1,348- and 1,196-byte messages, over DERP when `live`.
@JS @MainActor
func runBrowserHybridWireGuard(_ live: Bool) async throws(JSException) -> Int {
	try await BrowserWireGuardChecks.roundTrips(live: live, hybrid: true)
}

// Mean microseconds for one complete handshake exchange (initiation, response
// and the confirming data) in this browser, classic then hybrid, as JSON.
@JS @MainActor
func measureBrowserHandshakes() async throws(JSException) -> String {
	let rounds = 20
	var means: [String] = []
	for hybrid in [false, true] {
		let clock = ContinuousClock()
		let start = clock.now
		for _ in 0..<rounds { try BrowserWireGuardChecks.exchange(hybrid: hybrid) }
		let elapsed = start.duration(to: clock.now)
		let micros = elapsed.components.seconds * 1_000_000 + elapsed.components.attoseconds / 1_000_000_000_000
		means.append("\"\(hybrid ? "hybrid" : "classic")\":\(micros / Int64(rounds))")
	}
	return "{" + means.joined(separator: ",") + "}"
}

@MainActor
extension BrowserWireGuardChecks {
	/// One handshake and its confirming data between two fresh endpoints.
	static func exchange(hybrid: Bool) throws(JSException) {
		let firstKey = NodeKeyPair()
		let secondKey = NodeKeyPair()
		let clock = ContinuousClock()
		var first = Tunnel::Endpoint(key: firstKey.privateKey.clone(), clock: clock)
		var second = Tunnel::Endpoint(key: secondKey.privateKey.clone(), clock: clock)
		let id = Tunnel::PeerID(1)
		let psk = InlineArray<32, UInt8>(repeating: 0)
		first.upsertPeer(PeerConfig(id: id, key: secondKey.publicKey, psk: psk, hybrid: hybrid))
		second.upsertPeer(PeerConfig(id: id, key: firstKey.publicKey, psk: psk, hybrid: hybrid))
		let now = Duration.seconds(1_790_000_000)
		let initiation = first.send(to: id, packets: packets([[1, 2, 3, 4]]), unixTime: now)
		let response = second.receive(packets(wire(initiation)), unixTime: now)
		let confirmed = first.receive(packets(wire(response)), unixTime: now)
		let delivered = second.receive(packets(wire(confirmed)), unixTime: now)
		try requireBrowserFixture(delivered.toLocal.count == 1, "Measured handshake did not deliver data")
	}

	static func roundTrips(live: Bool, hybrid: Bool) async throws(JSException) -> Int {
		do {
			let firstKey = NodeKeyPair()
			let secondKey = NodeKeyPair()
			let clock = ContinuousClock()
			var first = Tunnel::Endpoint(key: firstKey.privateKey.clone(), clock: clock)
			var second = Tunnel::Endpoint(key: secondKey.privateKey.clone(), clock: clock)
			let id = Tunnel::PeerID(1)
			let psk = InlineArray<32, UInt8>(repeating: 0)
			first.upsertPeer(PeerConfig(id: id, key: secondKey.publicKey, psk: psk, hybrid: hybrid))
			second.upsertPeer(PeerConfig(id: id, key: firstKey.publicKey, psk: psk, hybrid: hybrid))
			var firstSocket = 0, secondSocket = 0
			var firstPending = ByteBuffer(), secondPending = ByteBuffer()
			defer {
				if firstSocket != 0 { BrowserHost.transport.release(firstSocket) }
				if secondSocket != 0 { BrowserHost.transport.release(secondSocket) }
			}
			if live {
				firstSocket = try await BrowserHost.transport.open(
					"wss://derp1f.tailscale.com/derp",
					subprotocol: "derp"
				)
				firstPending = try await BrowserDERPTransport.authenticate(firstSocket, key: firstKey.clone())
				secondSocket = try await BrowserHost.transport.open(
					"wss://derp1f.tailscale.com/derp",
					subprotocol: "derp"
				)
				secondPending = try await BrowserDERPTransport.authenticate(secondSocket, key: secondKey.clone())
			}
			for count in [1, 257, 1200] {
				let plaintext = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ count) }
				let outgoing = first.send(
					to: id,
					packets: BrowserWireGuardChecks.packets([plaintext]),
					unixTime: .seconds(1_790_000_000)
				)
				var wire = BrowserWireGuardChecks.wire(outgoing)
				if count == 1 {
					// W10 message sizes: the initiation carries the ML-KEM encapsulation key.
					try requireBrowserFixture(wire.map(\.count) == [hybrid ? 1348 : 148], "Unexpected initiation size")
				}
				if live {
					wire = try await BrowserWireGuardChecks.relay(
						wire,
						sender: firstSocket,
						receiver: secondSocket,
						source: firstKey.publicKey,
						destination: secondKey.publicKey,
						pending: &secondPending
					)
				}
				if count != 1 { try BrowserWireGuardChecks.rejectTampered(wire, by: &second) }
				var response = second.receive(BrowserWireGuardChecks.packets(wire), unixTime: .seconds(1_790_000_000))
				if count == 1 {
					try requireBrowserFixture(response.toLocal.isEmpty, "Handshake exposed plaintext")
					var answer = BrowserWireGuardChecks.wire(response)
					try requireBrowserFixture(answer.map(\.count) == [hybrid ? 1196 : 92], "Unexpected response size")
					if live {
						answer = try await BrowserWireGuardChecks.relay(
							answer,
							sender: secondSocket,
							receiver: firstSocket,
							source: secondKey.publicKey,
							destination: firstKey.publicKey,
							pending: &firstPending
						)
					}
					let confirmed = first.receive(
						BrowserWireGuardChecks.packets(answer),
						unixTime: .seconds(1_790_000_000)
					)
					wire = BrowserWireGuardChecks.wire(confirmed)
					if live {
						wire = try await BrowserWireGuardChecks.relay(
							wire,
							sender: firstSocket,
							receiver: secondSocket,
							source: firstKey.publicKey,
							destination: secondKey.publicKey,
							pending: &secondPending
						)
					}
					try BrowserWireGuardChecks.rejectTampered(wire, by: &second)
					response = second.receive(BrowserWireGuardChecks.packets(wire), unixTime: .seconds(1_790_000_000))
				}
				try BrowserWireGuardChecks.delivered(response, expected: plaintext)
				// Captured transport data cannot be delivered twice. The bad-tag
				// check above ran before the valid packet, proving rejection did not
				// consume the receive counter or expose plaintext.
				let replay = second.receive(BrowserWireGuardChecks.packets(wire), unixTime: .seconds(1_790_000_000))
				try requireBrowserFixture(replay.toLocal.isEmpty, "WireGuard replay accepted")

				let reversed = second.send(
					to: id,
					packets: BrowserWireGuardChecks.packets([plaintext]),
					unixTime: .seconds(1_790_000_000)
				)
				wire = BrowserWireGuardChecks.wire(reversed)
				if live {
					wire = try await BrowserWireGuardChecks.relay(
						wire,
						sender: secondSocket,
						receiver: firstSocket,
						source: secondKey.publicKey,
						destination: firstKey.publicKey,
						pending: &firstPending
					)
				}
				let returned = first.receive(BrowserWireGuardChecks.packets(wire), unixTime: .seconds(1_790_000_000))
				try BrowserWireGuardChecks.delivered(returned, expected: plaintext)
			}
			return 6
		} catch { throw JSException(message: "Browser WireGuard checks failed") }
	}
}
