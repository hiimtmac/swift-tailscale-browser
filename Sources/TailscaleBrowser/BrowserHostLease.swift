// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) import TailscaleBrowserSupport
#endif
import JavaScriptEventLoop
import JavaScriptKit

@MainActor
final class BrowserHostLease {
	private let events: JSObject
	private let closeTransports: @MainActor () -> Void
	private var listeners: [(String, JSClosure)] = []
	private var callbacks: [JSClosure] = []
	private var releaseHold: ((JSPromise.Result) -> Void)?
	private var request: JSPromise?

	init(events: JSObject, closeTransports: @escaping @MainActor () -> Void) {
		self.events = events
		self.closeTransports = closeTransports
	}

	func acquire(locks: JSObject, name: String) async throws(JSException) -> Bool {
		var resolveAcquisition: ((JSPromise.Result) -> Void)!
		let acquired = JSPromise { resolveAcquisition = $0 }
		let callback = JSClosure { arguments in
			guard arguments.first?.object != nil else {
				resolveAcquisition(.success(.boolean(false)))
				return .undefined
			}
			do throws(JSException) {
				try self.listen()
				let held = JSPromise { self.releaseHold = $0 }
				resolveAcquisition(.success(.boolean(true)))
				return held.jsValue
			} catch {
				self.removeListeners()
				resolveAcquisition(.failure(error.thrownValue))
				return .undefined
			}
		}
		callbacks.append(callback)
		do throws(JSException) {
			let options: JSObject = ["mode": .string("exclusive"), "ifAvailable": .boolean(true)]
			let result = try BrowserJavaScript.call(
				locks,
				"request",
				[name, options, callback]
			)
			guard let object = result.object, let promise = JSPromise(object) else {
				throw JSException(message: "Expected Web Locks request Promise")
			}
			request = promise
			let rejected = JSClosure { arguments in
				resolveAcquisition(.failure(arguments.first ?? .undefined))
				return .undefined
			}
			callbacks.append(rejected)
			try BrowserJavaScript.call(object, "catch", [rejected])
			let granted = try await acquired.value().boolean == true
			if !granted {
				_ = try await promise.value()
				releaseCallbacks()
			}
			return granted
		} catch {
			removeListeners()
			releaseHold?(.success(.undefined))
			releaseHold = nil
			if let request {
				do { _ = try await request.value() } catch {
					// Preserve the acquisition error after joining the failed host request.
				}
			}
			releaseCallbacks()
			throw error
		}
	}

	func release() async throws(JSException) {
		removeListeners()
		closeTransports()
		releaseHold?(.success(.undefined))
		releaseHold = nil
		defer { releaseCallbacks() }
		// Resolving the callback's Promise is not the lock release barrier.
		// Join navigator.locks.request before allowing sequential reacquisition.
		if let request { _ = try await request.value() }
	}

	private func listen() throws(JSException) {
		for name in ["pagehide", "online", "pageshow"] {
			let callback = JSClosure { arguments in
				if name != "pageshow" || arguments.first?.object?.persisted.boolean == true {
					self.closeTransports()
				}
				return .undefined
			}
			try BrowserJavaScript.call(events, "addEventListener", [name, callback])
			listeners.append((name, callback))
		}
	}

	private func removeListeners() {
		for (name, callback) in listeners {
			do { try BrowserJavaScript.call(events, "removeEventListener", [name, callback]) } catch {
				// Native EventTarget removal is nonthrowing with these valid arguments.
			}
		}
		listeners.removeAll()
	}

	private func releaseCallbacks() {
		callbacks.removeAll()
		request = nil
	}
}
