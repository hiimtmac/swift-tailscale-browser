// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptEventLoop
import JavaScriptKit

@MainActor
private final class BrowserCallbackProbe {
	var calls = 0

	func callback() -> JSClosure {
		JSClosure { _ in
			self.calls += 1
			return .number(Double(self.calls))
		}
	}
}

@JS
@MainActor
func runBrowserSwiftHostChecks() async throws(JSException) -> Int {
	let probe = BrowserCallbackProbe()
	let callback = probe.callback()
	try requireBrowserFixture(callback().number == 1, "Synchronous Swift callback failed")
	let promise = JSPromise.resolve(JSValue.undefined).then { _ in callback() }
	_ = try await promise.value()
	try requireBrowserFixture(probe.calls == 2, "Deferred Swift callback failed")
	let fixture = JSObject.global.browserSwiftHostFixture.object!
	var exceptions = 0
	for name in ["method", "getter", "constructor"] {
		do {
			let function = fixture[name].object!
			if name == "constructor" {
				_ = try JSThrowingFunction(function).new()
			} else {
				_ = try JSThrowingFunction(function)()
			}
		} catch {
			exceptions += 1
		}
	}
	try requireBrowserFixture(exceptions == 3, "JavaScript exceptions were lost")
	try requireBrowserFixture(callback().number == 3, "Callback failed after exception")
	return try await 5 + (BrowserStorageChecks.run()) + (BrowserHostClockChecks.run())
		+ (BrowserProgressDeadlineChecks.run())
}
