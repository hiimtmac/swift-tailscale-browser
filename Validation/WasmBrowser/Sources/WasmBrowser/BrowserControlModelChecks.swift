// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import Keys
import NIOCore
import Transport

// Inputs from ControlTests.MapPollingTests/MapStreamTests and RegistrationTests.
// Execute the linked production codecs/state on the actual browser SDK.
@JS @MainActor
func runBrowserControlModelChecks() async throws(JSException) -> Int {
	do {
		let identity = try await loadBrowserIdentity()
		let configuration = BrowserConfiguration(hostname: "wasm-browser")
		let request = ControlRegistration.request(
			configuration: configuration.registration,
			nodeKey: identity.node.nodeKeys.publicKey,
			networkLockKey: identity.node.networkLockKeys.publicKey,
			authKey: "unit-test-secret"
		)
		let bytes = try ControlJSON.encode(request)
		let roundTrip = try ControlJSON.decode(RegisterRequest.self, from: bytes.span)
		try requireBrowserFixture(roundTrip.auth?.authKey == "unit-test-secret", "Registration auth round trip")
		try requireBrowserFixture(
			roundTrip.nodeKey == request.nodeKey && roundTrip.nlKey == request.nlKey,
			"Registration identity"
		)
		try requireBrowserFixture(
			roundTrip.hostinfo.hostname == "wasm-browser" && !roundTrip.ephemeral,
			"Registration defaults"
		)
		let ephemeral = ControlRegistration.request(
			configuration: BrowserConfiguration(ephemeral: true).registration,
			nodeKey: identity.node.nodeKeys.publicKey,
			networkLockKey: identity.node.networkLockKeys.publicKey
		)
		let ephemeralBytes = try ControlJSON.encode(ephemeral)
		let decodedEphemeral = try ControlJSON.decode(RegisterRequest.self, from: ephemeralBytes.span)
		try requireBrowserFixture(decodedEphemeral.ephemeral && decodedEphemeral.auth == nil, "Ephemeral sign-in")
		_ = try ControlRegistration.validate(
			response: ControlJSON.decode(RegisterResponse.self, from: Array(#"{"MachineAuthorized":true}"#.utf8).span)
		)
		var denied = false
		do {
			_ = try ControlRegistration.validate(
				response: ControlJSON.decode(RegisterResponse.self, from: Array(#"{"Error":"denied"}"#.utf8).span)
			)
		} catch {
			// JSON decoding throws untyped errors, so the block's error is `any Error`.
			denied = (error as? RegistrationError) == .machineNotAuthorized(authURL: nil)
		}
		try requireBrowserFixture(denied, "Unauthorized registration accepted")
		let hosted = BrowserControlServer(BrowserConfiguration.hostedControlURL)
		let approved = "https://login.tailscale.com/a/test"
		try requireBrowserFixture(hosted?.loginError(approved) == .needsLogin(url: approved), "Hosted login")
		try requireBrowserFixture(
			hosted?.loginError("https://other.example/join") == .authenticationRejected,
			"Login host policy"
		)

		var wire = ByteBuffer()
		for text in [#"{"Node":{"ID":1},"Peers":[{"ID":2}]}"#, #"{"KeepAlive":true}"#] {
			wire.writeInteger(UInt32(text.utf8.count), endianness: .little)
			wire.writeString(text)
		}
		for split in 0...wire.readableBytes {
			var decoder = MapFrameDecoder()
			var first = wire.getSlice(at: 0, length: split)!
			var second = wire.getSlice(at: split, length: wire.readableBytes - split)!
			var decoded: [MapResponse] = []
			while let response = try decoder.next(from: &first) { decoded.append(response) }
			while let response = try decoder.next(from: &second) { decoded.append(response) }
			try decoder.finish()
			try requireBrowserFixture(
				decoded.count == 2 && decoded[0].node?.id == 1 && decoded[1].keepAlive,
				"Map framing split"
			)
		}
		for data: [UInt8] in [[0, 0, 0, 0], [1, 0, 0, 16], [1, 0, 0, 0, 123]] {
			var decoder = MapFrameDecoder()
			var input = ByteBuffer(bytes: data)
			var rejected = false
			do { _ = try decoder.next(from: &input) } catch { rejected = error == .invalidResponse }
			try requireBrowserFixture(rejected && decoder.bufferedBytes <= 1, "Malformed map framing accepted")
		}
		var partial = MapFrameDecoder()
		var input = ByteBuffer(bytes: [4, 0, 0, 0, 123])
		_ = try partial.next(from: &input)
		var truncated = false
		do { try partial.finish() } catch { truncated = error == .truncatedResponse }
		try requireBrowserFixture(truncated, "Truncated map accepted")

		var state = NetmapState()
		let initial = try ControlJSON.decode(
			MapResponse.self,
			from: Array(#"{"Node":{"ID":1},"Peers":[{"ID":2}]}"#.utf8).span
		)
		try state.apply(initial, now: .zero)
		let retained = state.snapshot
		let delta = try ControlJSON.decode(
			MapResponse.self,
			from: Array(#"{"PeersChangedPatch":[{"NodeID":2,"DERPRegion":42}]}"#.utf8).span
		)
		try state.apply(delta, now: .zero)
		try requireBrowserFixture(
			retained.peers[2]?.homeDerp == 0 && state.snapshot.peers[2]?.homeDerp == 42,
			"Map snapshot aliases updates"
		)
		try state.apply(
			ControlJSON.decode(MapResponse.self, from: Array(#"{"PeersRemoved":[2]}"#.utf8).span),
			now: .zero
		)
		try requireBrowserFixture(state.snapshot.peers.isEmpty, "Map peer removal lost")
		return 3
	} catch {
		throw JSException(message: "Browser native control model checks failed")
	}
}
