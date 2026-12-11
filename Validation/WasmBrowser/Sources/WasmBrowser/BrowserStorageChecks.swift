// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

@MainActor
enum BrowserStorageChecks {
	static func run() throws(JSException) -> Int {
		let fixture = JSObject.global.browserSwiftHostFixture.object!
		let storage = fixture.storage.object!
		let store = BrowserIdentityStore(storage: { storage })
		try requireBrowserFixture(store.read() == "", "Identity absence")
		try store.create("opaque-fixture")
		try requireBrowserFixture(store.read() == "opaque-fixture", "Identity round trip")
		try rejects("already exists") { try store.create("replacement") }
		try requireBrowserFixture(store.read() == "opaque-fixture", "Identity was overwritten")
		try requireBrowserFixture(storage.getItem!("unrelated").string == "keep", "Unrelated storage changed")
		for invalid in ["", String(repeating: "x", count: 4097)] {
			try rejects("size") { try store.create(invalid) }
			_ = storage.setItem!(BrowserIdentityStore.defaultKey, invalid)
			try rejects("Invalid stored") { _ = try store.read() }
		}
		_ = storage.setItem!(BrowserIdentityStore.defaultKey, 42)
		try rejects("Invalid stored") { _ = try store.read() }
		let denied = BrowserIdentityStore(storage: { () throws(JSException) in
			try BrowserJavaScript.get(fixture, "deniedStorage").object!
		})
		try rejects("Storage denied") { _ = try denied.read() }
		try rejects("Storage denied") { try denied.create("fixture") }
		let quota = BrowserIdentityStore(storage: { fixture.quotaStorage.object! })
		try rejects("Quota exceeded") { try quota.create("fixture") }
		// The default hosted identity adopts the earlier unscoped entry exactly once.
		_ = storage.removeItem!(BrowserIdentityStore.defaultKey)
		_ = storage.setItem!(BrowserIdentityStore.legacyKey, "legacy-fixture")
		try requireBrowserFixture(store.read() == "legacy-fixture", "Legacy identity not adopted")
		try requireBrowserFixture(
			storage.getItem!(BrowserIdentityStore.legacyKey) == .null
				&& storage.getItem!(BrowserIdentityStore.defaultKey).string == "legacy-fixture",
			"Legacy identity not moved"
		)
		// Other control servers and names never see the default identity.
		var custom = BrowserConfiguration(controlURL: "https://control.example.com/ts", identityName: "work")
		let scoped = BrowserIdentityStore(
			key: BrowserIdentityStore.key(scope: custom.identityScope),
			storage: { storage }
		)
		_ = storage.setItem!(BrowserIdentityStore.legacyKey, "legacy-fixture")
		try requireBrowserFixture(scoped.read() == "", "Scoped identity read another scope")
		try requireBrowserFixture(
			storage.getItem!(BrowserIdentityStore.legacyKey).string == "legacy-fixture",
			"Scoped identity adopted the legacy entry"
		)
		custom.identityName = "other"
		try requireBrowserFixture(custom.identityScope == "control.example.com/ts:other", "Identity scope format")
		// Forgetting removes this identity and any legacy copy, leaving other data.
		try store.remove()
		try requireBrowserFixture(store.read() == "", "Forgotten identity remained")
		try requireBrowserFixture(storage.getItem!(BrowserIdentityStore.legacyKey) == .null, "Legacy copy remained")
		try requireBrowserFixture(storage.getItem!("unrelated").string == "keep", "Forget changed unrelated storage")
		return 14
	}

	private static func rejects(
		_ text: String,
		_ operation: () throws(any Error) -> Void
	) throws(JSException) {
		do { try operation() } catch {
			// Firefox's Error.stack omits the message; JSException.description
			// prefers that stack. Assert the actual error payload across engines.
			let message = (error as? JSException)?.thrownValue.object?.message.string ?? String(describing: error)
			try requireBrowserFixture(message.contains(text), "Wrong identity error (expected \(text)): \(message)")
			return
		}
		throw JSException(message: "Missing identity error: \(text)")
	}
}
