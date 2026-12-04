// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) import TailscaleBrowserSupport
#endif
import JavaScriptKit

/// Browser message callbacks mutate this actor-owned byte queue synchronously.
/// No task is spawned per message, and no Wasm memory view escapes to JS.
/// The few WebSocket members used here are read dynamically; each read checks
/// its JavaScript type and treats a mismatch as a transport failure.
@MainActor
final class BrowserHostSocket {
	let object: JSObject
	var bufferedAmount: Double? { object.bufferedAmount.number }
	let changed = BrowserStateSignal()
	private let maximumBytes: Int
	private let maximumChunks: Int
	private var listeners: [(String, JSClosure)] = []
	private var chunks: [JSUint8Array] = []
	private var offset = 0
	private var buffered = 0
	private(set) var opened = false
	private(set) var closed = false
	private(set) var error: JSException?
	var reading = false
	var writing = false

	init(socket: JSObject, maximumBytes: Int, maximumChunks: Int) {
		object = socket
		self.maximumBytes = maximumBytes
		self.maximumChunks = maximumChunks
	}

	func listen(subprotocol: String) throws(JSException) {
		object.binaryType = .string("arraybuffer")
		try on("open") { _ in
			guard self.object.protocol.string == subprotocol else {
				self.fail(JSException(message: "Wrong WebSocket subprotocol")); return
			}
			self.opened = true
			self.changed.pulse()
		}
		try on("message") { event in
			guard !self.closed else { return }
			guard let data = event.data.object, data.isInstanceOf(Self.arrayBuffer),
				let length = data.byteLength.number
			else {
				self.fail(JSException(message: "Expected binary WebSocket message")); return
			}
			guard length > 0 else { return }
			guard length <= Double(self.maximumBytes - self.buffered), self.chunks.count < self.maximumChunks else {
				self.fail(JSException(message: "WebSocket receive buffer limit exceeded")); return
			}
			let count = Int(length)
			guard let bytes = JSUint8Array.construct(from: .object(Self.uint8Array.new(data))) else {
				self.fail(JSException(message: "Expected binary WebSocket message")); return
			}
			self.chunks.append(bytes)
			self.buffered += count
			self.changed.pulse()
		}
		try on("error") { _ in self.fail(JSException(message: "WebSocket transport error")) }
		try on("close") { event in
			guard self.error == nil else { return }
			guard let code = event.code.number.flatMap({ Int(exactly: $0) }), let reason = event.reason.string
			else {
				self.fail(JSException(message: "Invalid WebSocket close event")); return
			}
			guard code == 1000 else {
				self.fail(JSException(message: "WebSocket closed (\(code)): \(reason)")); return
			}
			self.closed = true
			self.changed.pulse()
		}
	}

	private func on(_ name: String, _ body: @escaping @MainActor (JSObject) -> Void) throws(JSException) {
		// Keep one explicit handle so removal uses the registered function identity.
		let callback = JSClosure { arguments in
			if let event = arguments.first?.object { body(event) }
			return .undefined
		}
		try BrowserJavaScript.call(object, "addEventListener", [name, callback])
		listeners.append((name, callback))
	}

	private static let arrayBuffer = JSObject.global.ArrayBuffer.function!
	private static let uint8Array = JSObject.global.Uint8Array.function!

	func fail(_ error: JSException) {
		guard self.error == nil else { return }
		self.error = error
		closed = true
		chunks.removeAll()
		offset = 0
		buffered = 0
		changed.pulse()
		do { try BrowserJavaScript.call(object, "close", [1000, "Transport stopped"]) } catch {
			// Preserve the initiating failure; closing an already failed socket is best effort.
		}
	}

	func release() {
		for (name, callback) in listeners {
			do { try BrowserJavaScript.call(object, "removeEventListener", [name, callback]) } catch {
				// Native EventTarget removal is nonthrowing for these valid arguments.
			}
		}
		listeners.removeAll()
		fail(JSException(message: "WebSocket aborted"))
	}

	func waitUntilOpen() async throws(JSException) {
		while !opened {
			try checkWritable()
			await changed.wait()
		}
		try checkWritable()
	}

	func checkWritable() throws(JSException) {
		if let error { throw error }
		guard !closed else { throw JSException(message: "WebSocket closed") }
		guard !Task.isCancelled else { throw JSException(message: "WebSocket operation cancelled") }
	}

	func read(maximum: Int) async throws(JSException) -> [UInt8] {
		while buffered == 0, !closed, error == nil {
			guard !Task.isCancelled else { throw JSException(message: "WebSocket operation cancelled") }
			await changed.wait()
		}
		if let error { throw error }
		guard !Task.isCancelled else { throw JSException(message: "WebSocket operation cancelled") }
		let count = min(maximum, buffered)
		var result: [UInt8] = []
		result.reserveCapacity(count)
		while result.count < count {
			let chunk = chunks[0]
			let length = min(chunk.length - offset, count - result.count)
			// JavaScriptKit 0.63 has no safe bulk-copy-to-Swift API. This retains
			// the existing indexed boundary, without its intermediate JS copy.
			for index in offset..<(offset + length) { result.append(chunk[index]) }
			offset += length
			if offset == chunk.length { chunks.removeFirst(); offset = 0 }
		}
		buffered -= count
		return result
	}
}
