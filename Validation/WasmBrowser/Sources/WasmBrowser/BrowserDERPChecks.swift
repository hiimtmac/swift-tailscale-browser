// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import Keys
import NIOCore
import Transport

// Two fresh DERP identities prove relay authentication and bidirectional packet
// transport. These fixture payloads are not WireGuard traffic or tailnet access.
@JS @MainActor
func runBrowserDERP() async throws(JSException) -> Int {
	do {
		let firstKey = NodeKeyPair()
		let secondKey = NodeKeyPair()
		let first = try await BrowserHost.transport.open("wss://derp1f.tailscale.com/derp", subprotocol: "derp")
		defer { BrowserHost.transport.release(first) }
		var firstPending = try await BrowserDERPTransport.authenticate(first, key: firstKey.clone())
		let second = try await BrowserHost.transport.open("wss://derp1f.tailscale.com/derp", subprotocol: "derp")
		defer { BrowserHost.transport.release(second) }
		var secondPending = try await BrowserDERPTransport.authenticate(second, key: secondKey.clone())
		for count in [1, 257, 1200] {
			let payload = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ count) }
			var outgoing = ByteBuffer()
			try PacketCodec.encode(to: secondKey.publicKey, payload: payload.span.bytes, into: &outgoing)
			try await BrowserDERPTransport.write(first, outgoing)
			let received = try await BrowserDERPTransport.receive(
				second,
				pending: &secondPending,
				from: firstKey.publicKey
			)
			try requireBrowserFixture(received == payload, "DERP packet payload mismatch")
			outgoing.clear()
			try PacketCodec.encode(to: firstKey.publicKey, payload: payload.span.bytes, into: &outgoing)
			try await BrowserDERPTransport.write(second, outgoing)
			let returned = try await BrowserDERPTransport.receive(
				first,
				pending: &firstPending,
				from: secondKey.publicKey
			)
			try requireBrowserFixture(returned == payload, "DERP packet payload mismatch")
		}
		return 6
	} catch {
		throw JSException(message: String(describing: error))
	}
}
