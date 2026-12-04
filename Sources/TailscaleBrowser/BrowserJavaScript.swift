// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) import TailscaleBrowserSupport
#endif
import JavaScriptEventLoop
import JavaScriptKit

/// The throwing dynamic boundary also catches property getters (notably
/// localStorage). Browser objects remain on the JavaScript main executor.
@MainActor
enum BrowserJavaScript {
	static func get(_ object: JSObject, _ name: String) throws(JSException) -> JSValue {
		try invoke(JSObject.global.Reflect.get.object!, arguments: [object, name])
	}

	static func invoke(
		_ function: JSObject,
		this: JSObject? = nil,
		arguments: [any ConvertibleToJSValue] = []
	) throws(JSException) -> JSValue {
		do { return try JSThrowingFunction(function)(this: this, arguments: arguments) } catch let error
			as JSException
		{
			throw error
		} catch { throw JSException(message: "JavaScript call failed: \(error)") }
	}

	@discardableResult
	static func call(
		_ object: JSObject,
		_ name: String,
		_ arguments: [any ConvertibleToJSValue] = []
	) throws(JSException) -> JSValue {
		guard let function = try get(object, name).object else {
			throw JSException(message: "Browser method unavailable: \(name)")
		}
		return try invoke(function, this: object, arguments: arguments)
	}

	static func construct(
		_ constructor: JSObject,
		_ arguments: [any ConvertibleToJSValue] = []
	) throws(JSException) -> JSObject {
		do { return try JSThrowingFunction(constructor).new(arguments: arguments) } catch let error as JSException {
			throw error
		} catch { throw JSException(message: "Browser constructor failed: \(error)") }
	}

	static func value(_ value: JSValue) async throws(JSException) -> JSValue {
		guard let object = value.object, let promise = JSPromise(object) else {
			throw JSException(message: "Expected browser Promise")
		}
		return try await promise.value()
	}
}
