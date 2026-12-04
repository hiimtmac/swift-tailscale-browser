// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) import TailscaleBrowserSupport
#endif
import JavaScriptKit
import Synchronization

@MainActor
final class BrowserHostTransport<C: Clock<Duration>> {
	private let clock: C
	private let socketConstructor: JSObject
	private let fetch: JSObject
	private let maximumBytes: Int
	private let maximumChunks: Int
	private let highWaterBytes: Int
	private let timeout: Duration
	private var serial = 0
	private var sockets: [Int: BrowserHostSocket] = [:]
	private var fetches: [Int: JSObject] = [:]

	init(
		clock: C,
		socketConstructor: JSObject = JSObject.global.WebSocket.object!,
		fetch: JSObject = JSObject.global.fetch.object!,
		maximumBytes: Int = 1024 * 1024,
		maximumChunks: Int = 1024,
		highWaterBytes: Int = 128 * 1024,
		timeout: Duration = .seconds(15)
	) {
		self.clock = clock
		self.socketConstructor = socketConstructor
		self.fetch = fetch
		self.maximumBytes = maximumBytes
		self.maximumChunks = maximumChunks
		self.highWaterBytes = highWaterBytes
		self.timeout = timeout
	}

	var resourceCount: Int { sockets.count }
	var pendingFetchCount: Int { fetches.count }
	var pendingReadCount: Int { sockets.values.filter(\.reading).count }

	func openControl(url socketURL: String, handshake: String) async throws(JSException) -> Int {
		let url = try BrowserJavaScript.construct(JSObject.global.URL.object!, [socketURL])
		try BrowserJavaScript.call(url.searchParams.object!, "set", ["X-Tailscale-Handshake", handshake])
		return try await open(url.href.string!, subprotocol: "tailscale-control-protocol")
	}

	func openFixtureControl(origin base: String, handshake: String) async throws(JSException) -> Int {
		let origin = try BrowserJavaScript.construct(JSObject.global.URL.object!, [base])
		guard origin.origin.string == JSObject.global.location.origin.string,
			origin.hostname.string == "127.0.0.1", origin.protocol.string == "http:"
		else { throw JSException(message: "Expected loopback fixture origin") }
		let url = try BrowserJavaScript.construct(JSObject.global.URL.object!, ["/control/ts2021", origin])
		url.protocol = .string("ws:")
		try BrowserJavaScript.call(url.searchParams.object!, "set", ["X-Tailscale-Handshake", handshake])
		return try await open(url.href.string!, subprotocol: "tailscale-control-protocol")
	}

	func fetchText(_ url: String) async throws(JSException) -> String {
		let abort = try BrowserJavaScript.construct(JSObject.global.AbortController.object!)
		serial += 1
		let id = serial
		fetches[id] = abort
		defer { fetches.removeValue(forKey: id) }
		return try await bounded(stop: { self.abortFetch(id, reason: $0) }) {
			() async throws(JSException) -> String in
			guard let abort = self.fetches[id] else { throw JSException(message: "Fetch cancelled") }
			let options: JSObject = ["credentials": .string("omit"), "signal": abort.signal]
			let responseValue = try await BrowserJavaScript.value(
				BrowserJavaScript.invoke(self.fetch, arguments: [url, options])
			)
			guard let response = responseValue.object else { throw JSException(message: "Missing HTTP response") }
			guard response.ok.boolean == true else {
				if let body = response.body.object {
					_ = try await BrowserJavaScript.value(BrowserJavaScript.call(body, "cancel"))
				}
				throw JSException(message: "HTTP status \(response.status)")
			}
			guard let body = response.body.object else { throw JSException(message: "Missing HTTP body") }
			guard let reader = try BrowserJavaScript.call(body, "getReader").object else {
				throw JSException(message: "Missing HTTP body reader")
			}
			defer {
				do { try BrowserJavaScript.call(reader, "releaseLock") } catch {
					// Every read has settled; native releaseLock cannot fail here.
				}
			}
			var chunks: [JSObject] = []
			var count = 0
			while true {
				let value = try await BrowserJavaScript.value(BrowserJavaScript.call(reader, "read"))
				guard let next = value.object else { throw JSException(message: "Invalid HTTP body chunk") }
				if next.done.boolean == true { break }
				guard let chunk = next.value.object, let bytes = JSUint8Array.construct(from: .object(chunk)) else {
					throw JSException(message: "Invalid HTTP body bytes")
				}
				guard bytes.length <= 64 * 1024 - count else {
					_ = try await BrowserJavaScript.value(BrowserJavaScript.call(reader, "cancel"))
					throw JSException(message: "HTTP body limit exceeded")
				}
				if bytes.length > 0 { chunks.append(chunk); count += bytes.length }
			}
			let bytes = JSUint8Array(length: count)
			var offset = 0
			for chunk in chunks {
				try BrowserJavaScript.call(bytes.jsObject, "set", [chunk, offset])
				offset += Int(chunk.length.number!)
			}
			let decoderOptions: JSObject = ["fatal": .boolean(true)]
			let decoder = try BrowserJavaScript.construct(
				JSObject.global.TextDecoder.object!,
				["utf-8", decoderOptions]
			)
			guard let text = try BrowserJavaScript.call(decoder, "decode", [bytes]).string else {
				throw JSException(message: "Invalid HTTP text")
			}
			return text
		}
	}

	func open(_ url: String, subprotocol: String) async throws(JSException) -> Int {
		let object = try BrowserJavaScript.construct(socketConstructor, [url, [subprotocol]])
		let socket = BrowserHostSocket(socket: object, maximumBytes: maximumBytes, maximumChunks: maximumChunks)
		serial += 1
		let id = serial
		sockets[id] = socket
		publishResourceCount()
		do throws(JSException) {
			try socket.listen(subprotocol: subprotocol)
			try await bounded(stop: { socket.fail($0) }) { () async throws(JSException) in
				try await socket.waitUntilOpen()
			}
			return id
		} catch {
			release(id)
			throw error
		}
	}

	func read(_ id: Int, maximum: Int, idle: Bool = false) async throws(JSException) -> [UInt8] {
		let socket = try lookup(id)
		guard maximum > 0, maximum <= maximumBytes else { throw JSException(message: "Invalid read bound") }
		guard !socket.reading else { throw JSException(message: "Concurrent read") }
		socket.reading = true
		defer { socket.reading = false }
		// An idle read (a map long-poll or DERP after setup) waits for the
		// peer's next keepalive, not for an exchange: bound it by Go's 120 s
		// map watchdog and DERP receive timeout (CL2, D15), not 15 s.
		return try await bounded(
			timeout: idle ? Self.idleTimeout : timeout,
			stop: { socket.fail($0) }
		) { () async throws(JSException) in
			try await socket.read(maximum: maximum)
		}
	}

	func write(_ id: Int, bytes: [UInt8]) async throws(JSException) {
		let socket = try lookup(id)
		guard bytes.count <= highWaterBytes else { throw JSException(message: "Invalid write bound") }
		guard !socket.writing else { throw JSException(message: "Concurrent write") }
		socket.writing = true
		defer { socket.writing = false }
		try await bounded(stop: { socket.fail($0) }) { () async throws(JSException) in
			while true {
				guard let queued = socket.bufferedAmount else {
					throw JSException(message: "Expected WebSocket bufferedAmount")
				}
				if queued <= Double(self.highWaterBytes - bytes.count) { break }
				try socket.checkWritable()
				await withTaskGroup(of: Void.self) { group in
					group.addTask { await socket.changed.wait() }
					group.addTask {
						do { try await self.clock.sleep(for: .milliseconds(1)) } catch {
							// Cancellation joins the losing wakeup; the outer deadline owns failure.
						}
					}
					_ = await group.next()
					group.cancelAll()
				}
			}
			try socket.checkWritable()
			try BrowserJavaScript.call(socket.object, "send", [JSUint8Array(bytes)])
		}
	}

	func release(_ id: Int) {
		sockets.removeValue(forKey: id)?.release()
		publishResourceCount()
	}

	private func publishResourceCount() {
		// Existing opt-in fixture diagnostics expose counts only, never peer or key data.
		if JSObject.global.browserTailnetDiagnosticsEnabled.boolean == true {
			JSObject.global.browserTailnetSocketCount = .number(Double(sockets.count))
		}
	}

	func cancelPendingOperations() {
		for id in Array(sockets.keys) { release(id) }
		for id in Array(fetches.keys) { abortFetch(id) }
	}

	private func lookup(_ id: Int) throws(JSException) -> BrowserHostSocket {
		guard let socket = sockets[id] else { throw JSException(message: "Unknown WebSocket handle") }
		return socket
	}

	/// The watchdog actively stops host I/O before the task group joins it.
	/// Cancelling a Swift task alone cannot interrupt a JavaScript Promise.
	/// Go's control map watchdog and DERP receive timeout.
	static var idleTimeout: Duration { .seconds(120) }

	private func bounded<Value: Sendable>(
		timeout: Duration? = nil,
		stop: @escaping @MainActor @Sendable (JSException) -> Void,
		operation: @escaping @MainActor @Sendable () async throws(JSException) -> Value
	) async throws(JSException) -> Value {
		let finished = Mutex(false)
		do {
			try Task.checkCancellation()
			return try await withThrowingTaskGroup(of: Value.self) { group in
				group.addTask { try await operation() }
				group.addTask { @MainActor @Sendable in
					let error: JSException
					do {
						try await self.clock.sleep(for: timeout ?? self.timeout)
						try Task.checkCancellation()
						error = JSException(message: "Browser operation timed out")
					} catch {
						if !finished.withLock({ $0 }) { stop(JSException(message: "Browser operation cancelled")) }
						throw error
					}
					stop(error)
					throw error
				}
				defer { finished.withLock { $0 = true }; group.cancelAll() }
				guard let value = try await group.next() else { throw CancellationError() }
				return value
			}
		} catch let error as JSException { throw error } catch {
			let failure = JSException(message: "Browser operation cancelled")
			stop(failure)
			throw failure
		}
	}

	private func abortFetch(
		_ id: Int,
		reason: JSException = JSException(message: "Browser node stopped or resumed")
	) {
		guard let abort = fetches[id] else { return }
		do { try BrowserJavaScript.call(abort, "abort", [reason.thrownValue]) } catch {
			// Native AbortController.abort() accepts any JavaScript reason value.
		}
	}
}
