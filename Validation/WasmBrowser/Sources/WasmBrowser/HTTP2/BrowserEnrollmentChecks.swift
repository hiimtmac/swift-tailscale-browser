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

@JSFunction(from: .snippet("/JavaScript/browser-transport.mjs"))
func browserFixtureMapReady(_ url: String) async throws(JSException)

@JSONSerializable @JSONDeserializable
private struct BrowserEnrollmentSummary {
	let nodeID: Int64
	let peers: Int
	let mapMessages: Int
	let deniedKeyRejected: Bool
}

/// Disposable local Headscale fixture only. JS supplies the enrollment key in
/// memory; it is never written to identity storage or included in diagnostics.
@JS @MainActor
func runBrowserEnrollment(
	_ baseURL: String,
	_ authority: String,
	_ authKey: String,
	_ mode: String
) async throws(JSException) -> String {
	var stage = "identity"
	do {
		let identity = try await loadBrowserIdentity()
		stage = "bootstrap"
		let json = try await BrowserHost.transport.fetchText(baseURL + "/control/key?v=130")
		let key = try JSONDeserializer().deserialize(BrowserControlKey.self, from: json.utf8Span)
		let handshake = try ControlNoiseHandshake(
			machineKey: identity.node.machineKeys.privateKey,
			controlKey: MachinePublicKey(text: key.publicKey),
			version: 130
		)
		let socket = try await BrowserHost.transport.openFixtureControl(
			origin: baseURL,
			handshake: ControlHandshakeHeader.encode(handshake.initiation)
		)
		defer { BrowserHost.transport.release(socket) }
		stage = "handshake"
		let answer = try await browserFixtureReadExactly(socket, count: 51)
		let session = try handshake.finish(response: answer.span, machineKey: identity.node.machineKeys.privateKey)
		let noise = session.withDirectionalKeys { tx, rx, _ in
			ControlNoiseHandler(tx: .init(cipher: tx), rx: .init(cipher: rx))
		}
		let connection = try BrowserControlConnection(socket: socket, noise: noise, clock: ContinuousClock())
		defer { connection.stop() }
		let nodeKey = identity.node.nodeKeys.publicKey
		let configuration = RegistrationConfiguration(hostname: "wasm-" + mode, clientName: "browser")
		var request = ControlRegistration.request(
			configuration: configuration,
			nodeKey: nodeKey,
			networkLockKey: identity.node.networkLockKeys.publicKey,
			authKey: authKey.isEmpty ? nil : authKey
		)
		var deniedKeyRejected = false
		if mode == "initial" {
			stage = "invalid-key rejection"
			var invalid = request
			invalid.auth = RegisterAuth(authKey: "invalid-disposable-fixture-key")
			try await connection.request(
				authority: authority,
				path: "/machine/register",
				nodeKey: nodeKey.description,
				body: ControlJSON.encode(invalid)
			)
			let (status, deniedBody) = try await connection.collect()
			stage = "invalid-key rejection (HTTP \(status))"
			if status == 200 {
				let response = try ControlJSON.decode(RegisterResponse.self, from: deniedBody.readableBytesUInt8Span)
				do { _ = try ControlRegistration.validate(response: response) } catch {
					if case .machineNotAuthorized = error { deniedKeyRejected = true }
				}
			} else {
				deniedKeyRejected = status == 401
			}
			try requireBrowserFixture(deniedKeyRejected, "Invalid enrollment key was not rejected")
		}
		stage = "registration"
		try await connection.request(
			authority: authority,
			path: "/machine/register",
			nodeKey: nodeKey.description,
			body: ControlJSON.encode(request)
		)
		request.auth = nil
		let (status, body) = try await connection.collect()
		stage = "registration (HTTP \(status))"
		try requireBrowserFixture(status == 200, "Registration HTTP status")
		_ = try ControlRegistration.validate(
			response: ControlJSON.decode(RegisterResponse.self, from: body.readableBytesUInt8Span)
		)
		stage = "network map"
		var map = MapRequest()
		map.nodeKey = nodeKey
		map.discoKey = identity.node.discoKeys.publicKey
		map.stream = true
		map.keepAlive = true
		map.hostInfo = request.hostinfo
		try await connection.request(
			authority: authority,
			path: "/machine/map",
			nodeKey: nodeKey.description,
			body: ControlJSON.encode(map)
		)
		var decoder = MapFrameDecoder()
		var state = NetmapState()
		var messages = 0
		var announced = false
		var announcedHome = false
		for _ in 0..<1024 {
			var result = try connection.takeResponse()
			if let status = result.status { try requireBrowserFixture(status == 200, "Map HTTP status") }
			while let response = try decoder.next(from: &result.body) {
				try state.apply(response, now: .zero)
				messages += 1
				guard let node = state.snapshot.node else { continue }
				stage = "map identity and addresses"
				try requireBrowserFixture(
					node.key == nodeKey && !node.addresses.isEmpty,
					"Map identity or addresses missing"
				)
				stage = "map relay metadata"
				try requireBrowserFixture(state.snapshot.derpMap?.regions[999] != nil, "Map relay missing")
				if !announcedHome {
					// P6: publish the home relay with an OmitPeers request on a second
					// stream while the map stream stays open; the peer arrival below
					// must still come through the original stream.
					announcedHome = true
					stage = "relay announcement on a second stream"
					var announcement = map
					announcement.stream = false
					announcement.keepAlive = false
					announcement.omitPeers = true
					announcement.setDERP(preferred: 999, latencies: nil)
					let announcementStatus = try await connection.exchangeAuxiliary(
						authority: authority,
						path: "/machine/map",
						nodeKey: nodeKey.description,
						body: ControlJSON.encode(announcement)
					)
					try requireBrowserFixture(announcementStatus == 200, "Second-stream announcement HTTP status")
				}
				stage = "peer arrival"
				if mode == "initial", !announced {
					try requireBrowserFixture(state.snapshot.peers.isEmpty, "Initial map unexpectedly has peers")
					announced = true
					try await browserFixtureMapReady(baseURL + "/fixture/map-ready")
				}
				if !state.snapshot.peers.isEmpty {
					try requireBrowserFixture(state.snapshot.peers.count == 1, "Unexpected peer count")
					if mode == "initial" {
						try requireBrowserFixture(
							messages >= 2 && response.peersChanged?.isEmpty == false,
							"Missing incremental peer map"
						)
					}
					let summary = BrowserEnrollmentSummary(
						nodeID: node.id,
						peers: state.snapshot.peers.count,
						mapMessages: messages,
						deniedKeyRejected: deniedKeyRejected
					)
					let bytes: GrowableSerializationBytes = try JSONSerializer().serialize(summary)
					return try String(copying: UTF8Span(validating: bytes.span))
				}
			}
			if result.ended { try decoder.finish(); throw MapPollingError.truncatedResponse }
			try await connection.read()
		}
		throw MapPollingError.invalidResponse
	} catch {
		// Stage names are fixed strings: no auth key, response body or private key
		// may escape through a provider's description of malformed input.
		throw JSException(message: "Browser enrollment failed during " + stage)
	}
}
