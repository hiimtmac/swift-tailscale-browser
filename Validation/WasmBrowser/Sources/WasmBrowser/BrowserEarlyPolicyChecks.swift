// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import Transport

// Same inputs as native ControlEarlyPayloadTests and RegistrationTests. Both
// framing and JSON validation execute the exact linked production sources.
@JS @MainActor
func runBrowserEarlyPolicyChecks() async throws(JSException) -> Int {
	do {
		let challenge = Array("{\"nodeKeyChallenge\":null}".utf8)
		let framed = [UInt8(255), 255, 255, 84, 83, 0, 0, 0, UInt8(challenge.count)] + challenge
		for length in 0..<framed.count {
			try requireBrowserFixture(
				ControlEarlyPayload.bytesToSkip(in: framed.span.extracting(..<length)) == nil,
				"Early payload consumed an incomplete prefix"
			)
		}
		try requireBrowserFixture(
			ControlEarlyPayload.bytesToSkip(in: framed.span) == framed.count,
			"Early payload framing"
		)
		let ordinary: [UInt8] = [0, 0, 0, 4, 0, 0, 0, 0, 0]
		try requireBrowserFixture(
			ControlEarlyPayload.bytesToSkip(in: ordinary.span) == 0,
			"HTTP2 prefix was discarded"
		)
		let tooLong: [UInt8] = [255, 255, 255, 84, 83, 0, 160, 0, 1]
		var bounded = false
		do {
			_ = try ControlEarlyPayload.bytesToSkip(in: tooLong.span)
		} catch {
			bounded = error == .tooLong
		}
		try requireBrowserFixture(bounded, "Early payload length limit")
		let key = "chalpub:" + String(repeating: "01", count: 32)
		for text in ["null", "{}", "{\"nodeKeyChallenge\":null}", "{\"nodeKeyChallenge\":\"\(key)\",\"future\":true}"] {
			try ControlEarlyPayload.validateChallenge(Array(text.utf8).span)
		}
		for text in ["", "[]", "{", "{\"nodeKeyChallenge\":\"test\"}", "{\"nodeKeyChallenge\":123}"] {
			var rejected = false
			do {
				try ControlEarlyPayload.validateChallenge(Array(text.utf8).span)
			} catch {
				rejected = error == .invalidChallenge
			}
			try requireBrowserFixture(rejected, "Invalid early challenge accepted")
		}
		return 3
	} catch {
		throw JSException(message: "Browser early policy failed: \(error)")
	}
}
