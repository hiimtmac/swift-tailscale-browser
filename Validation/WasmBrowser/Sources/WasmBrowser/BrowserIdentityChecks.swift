// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import JavaScriptKit
import Keys
import Serialization
import SerializationJSON
import Transport

@JSONSerializable @JSONDeserializable
struct BrowserPublicIdentity {
	let created: Bool
	let machine: String
	let node: String
	let networkLock: String
	let discovery: String
}

@JS @MainActor
func browserIdentitySummary() async throws(JSException) -> String {
	let identity = try await loadBrowserIdentity()
	do {
		return try browserIdentityJSON(
			BrowserPublicIdentity(
				created: identity.created,
				machine: identity.node.machineKeys.publicKey.description,
				node: identity.node.nodeKeys.publicKey.description,
				networkLock: identity.node.networkLockKeys.publicKey.description,
				discovery: identity.node.discoKeys.publicKey.description
			)
		)
	} catch {
		throw JSException(message: "Browser identity summary could not be encoded")
	}
}

// Hostile persisted inputs are terminal; callers never silently replace them.
@JS @MainActor
func runBrowserIdentityChecks() async throws(JSException) -> Int {
	let key = "privkey:" + String(repeating: "01", count: 32)
	let lockKey = "nlpriv:" + String(repeating: "01", count: 64)
	let valid = "{\"version\":1,\"machineKey\":\"\(key)\",\"networkLockKey\":\"\(lockKey)\",\"nodeKey\":\"\(key)\"}"
	let invalid = [
		"", "null", "{}", "[]", "{", String(repeating: "x", count: 4097),
		valid.replacing("\"version\":1", with: "\"version\":2"),
		valid.replacing("\"machineKey\":\"\(key)\"", with: "\"machineKey\":\"invalid\""),
		valid.replacing("\"nodeKey\":\"\(key)\"", with: "\"nodeKey\":\"invalid\""),
		valid.replacing("\"networkLockKey\":\"\(lockKey)\"", with: "\"networkLockKey\":\"invalid\""),
	]
	for text in invalid {
		var rejected = false
		do {
			_ = try decodeBrowserIdentity(text)
		} catch {
			rejected = true
		}
		try requireBrowserFixture(rejected, "Invalid persisted identity accepted")
	}
	do {
		let first = try decodeBrowserIdentity(valid)
		let second = try decodeBrowserIdentity(valid)
		try requireBrowserFixture(first.machineKeys == second.machineKeys, "Stored machine key changed")
		try requireBrowserFixture(first.nodeKeys == second.nodeKeys, "Stored node key changed")
		try requireBrowserFixture(first.networkLockKeys == second.networkLockKeys, "Stored network-lock key changed")
		try requireBrowserFixture(first.discoKeys != second.discoKeys, "Stored discovery key did not rotate")
	} catch {
		throw JSException(message: "Identity restore check failed")
	}
	return invalid.count + 1
}

// Preserve the white-box export's JavaScript error boundary while networking
// identity parsing lives behind the core browser provider interface.
@MainActor
func loadBrowserIdentity() async throws(JSException) -> BrowserIdentity {
	do {
		return try await loadBrowserIdentity(scope: BrowserConfiguration().identityScope)
	} catch {
		throw JSException(message: error.message)
	}
}
