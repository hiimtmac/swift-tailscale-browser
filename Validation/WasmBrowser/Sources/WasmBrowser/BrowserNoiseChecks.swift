// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import Keys
import Serialization
import SerializationJSON
import NIOCore
import Noise
import Transport

// The persisted, unregistered machine establishes the encrypted control transport.
// No registration/map request or account credential is sent by this check.
@JS @MainActor
func runBrowserNoise() async throws(JSException) -> Int {
	do {
		let json = try await BrowserHost.transport.fetchText("https://controlplane.tailscale.com/key?v=130")
		let response = try JSONDeserializer().deserialize(BrowserControlKey.self, from: json.utf8Span)
		let controlKey = try MachinePublicKey(text: response.publicKey)
		let identity = try await loadBrowserIdentity()
		let handshake = try ControlNoiseHandshake(
			machineKey: identity.node.machineKeys.privateKey,
			controlKey: controlKey,
			version: 130
		)
		let socket = try await BrowserHost.transport.openControl(
			url: BrowserControlServer(BrowserConfiguration.hostedControlURL)!.socketURL,
			handshake: ControlHandshakeHeader.encode(handshake.initiation)
		)
		defer { BrowserHost.transport.release(socket) }
		let bytes = try await browserFixtureReadExactly(socket, count: 51)
		let session = try handshake.finish(response: bytes.span, machineKey: identity.node.machineKeys.privateKey)
		try requireBrowserFixture(session.role == .initiator, "Unexpected Noise role")
		try requireBrowserFixture(session.description == "Session([redacted])", "Noise diagnostics exposed secrets")
		var codecs = BrowserControlCodecs(session: session)
		// Send only the HTTP/2 connection preface and empty SETTINGS. No stream,
		// registration, map request or account credential is sent.
		let preface = Array("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8) + [0, 0, 0, 4, 0, 0, 0, 0, 0]
		var wire = ByteBuffer()
		try codecs.transmit.encode(preface.span, into: &wire)
		try await BrowserHost.transport.write(socket, bytes: Array(wire.readableBytesView))
		var pending = ByteBuffer()
		while true {
			if let plaintext = try codecs.receive.decode(from: &pending) {
				if plaintext.readableBytes == 0 { continue }
				// TS2021 may send an early challenge before HTTP/2. This check
				// authenticates the record, without interpreting or accepting that
				// application payload. Full early-JSON and HTTP/2 policy stay open.
				try requireBrowserFixture(plaintext.readableBytes <= 4077, "Noise plaintext bound exceeded")
				break
			}
			let incoming = try await BrowserHost.transport.read(socket, maximum: 1024)
			try requireBrowserFixture(incoming.count > 0, "Premature Noise record EOF")
			try requireBrowserFixture(pending.readableBytes + incoming.count <= 8192, "Noise receive bound exceeded")
			pending.discardReadBytes()
			pending.writeBytes(incoming)
		}
		return 2
	} catch {
		throw JSException(message: String(describing: error))
	}
}
