// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptKit

@JS @MainActor
func runBrowserSwiftTransportChecks() async throws(JSException) -> Int {
	try await BrowserSwiftTransportChecks.run()
}

/// Ports the host adapter regressions into the Swift/Wasm consumer. Browser
/// doubles supply events; the production Swift implementation owns all policy.
@MainActor
enum BrowserSwiftTransportChecks {
	private static var fixture: JSObject { JSObject.global.browserSwiftHostFixture.object! }

	static func run() async throws(JSException) -> Int {
		let clock = BrowserManualClock()
		let host = BrowserHostTransport(
			clock: clock,
			socketConstructor: fixture.WebSocket.object!,
			fetch: fixture.fetch.object!,
			maximumBytes: 8,
			highWaterBytes: 4
		)
		var checks = 0
		do {
			let id = try await host.open("wss://fixture.invalid/derp", subprotocol: "derp")
			let socket = fixture.socket.object!
			_ = socket.message!([0, 1]); _ = socket.message!([2, 255, 4])
			try await requireBrowserFixture(host.read(id, maximum: 3) == [0, 1, 2], "Coalesced stream read")
			try await requireBrowserFixture(host.read(id, maximum: 3) == [255, 4], "Partial stream read")
			_ = socket.close!()
			try await requireBrowserFixture(host.read(id, maximum: 1) == [], "Normal stream EOF")
			host.release(id); checks += 1
			for (input, error) in [([Int](repeating: 1, count: 9).jsValue, "buffer limit"), ("text".jsValue, "binary")]
			{
				let id = try await host.open("wss://fixture.invalid/derp", subprotocol: "derp")
				_ = fixture.socket.object!.message!(input)
				try await rejects(error) { _ = try await host.read(id, maximum: 1) }
				try requireBrowserFixture(fixture.socket.readyState.number == 3, "Failed socket stayed open")
				host.release(id); checks += 1
			}
			for (mode, error) in [("reject", "1008"), ("wrong", "subprotocol")] {
				fixture.mode = .string(mode)
				try await rejects(error) { _ = try await host.open("wss://fixture.invalid/derp", subprotocol: "derp") }
				checks += 1
			}
			// Cancelling the Swift parent must interrupt the host Promise and join
			// its deadline task, even without an explicit transport-wide shutdown.
			for fetching in [false, true] {
				fixture.mode = .string("timeout"); fixture.response = .string("pending")
				try await withThrowingTaskGroup(of: Void.self) { group in
					group.addTask { @MainActor @Sendable in
						try await rejects("cancelled") {
							if fetching {
								_ = try await host.fetchText("https://fixture.invalid/key")
							} else {
								_ = try await host.open("wss://fixture.invalid/derp", subprotocol: "derp")
							}
						}
					}
					_ = await clock.waitForSleepers(1)
					group.cancelAll()
					try await group.waitForAll()
				}
				try requireBrowserFixture(
					host.resourceCount == 0 && host.pendingFetchCount == 0,
					"Cancelled host work retained"
				)
				let sleepers = await clock.pendingSleepCount
				try requireBrowserFixture(sleepers == 0, "Cancelled deadline retained")
				checks += 1
			}
			fixture.mode = .string("open")
			let limited = BrowserHostTransport(
				clock: clock,
				socketConstructor: fixture.WebSocket.object!,
				fetch: fixture.fetch.object!,
				maximumChunks: 2
			)
			let limitedID = try await limited.open("wss://fixture.invalid/derp", subprotocol: "derp")
			for _ in 0..<3 { _ = fixture.socket.object!.message!([1]) }
			try await rejects("buffer limit") { _ = try await limited.read(limitedID, maximum: 1) }
			limited.release(limitedID); checks += 1
			for (mode, expected) in [("ok", ""), ("status", "503"), ("limit", "body limit"), ("encoding", "TypeError")]
			{
				fixture.response = .string(mode)
				if expected.isEmpty {
					try await requireBrowserFixture(
						host.fetchText("https://fixture.invalid/key") == "{\"publicKey\":\"mkey:test\"}",
						"Fetch body"
					)
				} else {
					try await rejects(expected) { _ = try await host.fetchText("https://fixture.invalid/key") }
				}
				checks += 1
			}
			// The sleep barrier proves each operation has entered its deadline scope.
			for scenario in ["read-abort", "read-timeout", "write-abort", "write-timeout", "write-copy"] {
				let id = try await host.open("wss://fixture.invalid/derp", subprotocol: "derp")
				let socket = fixture.socket.object!
				socket.bufferedAmount = .number(4)
				try await withThrowingTaskGroup(of: Void.self) { group in
					group.addTask { @MainActor @Sendable in
						if scenario == "write-copy" {
							try await host.write(id, bytes: [1, 2])
						} else {
							try await rejects(scenario.hasSuffix("timeout") ? "timed out" : "aborted") {
								if scenario.hasPrefix("read") {
									_ = try await host.read(id, maximum: 1)
								} else {
									try await host.write(id, bytes: [1])
								}
							}
						}
					}
					group.addTask { @MainActor @Sendable in
						_ = await clock.waitForSleepers(scenario.hasPrefix("write") ? 2 : 1)
						if scenario.hasPrefix("read") {
							try await rejects("Concurrent read") { _ = try await host.read(id, maximum: 1) }
						} else {
							try await rejects("Concurrent write") { try await host.write(id, bytes: [2]) }
						}
						if scenario == "write-copy" {
							try requireBrowserFixture(
								fixture.socket.sent.length.number == 0,
								"Write bypassed backpressure"
							)
							fixture.socket.bufferedAmount = .number(0)
							await clock.advance(by: .milliseconds(1))
						} else if scenario.hasSuffix("timeout") {
							await clock.advance(by: .seconds(15))
						} else {
							host.release(id)
						}
					}
					try await group.waitForAll()
				}
				if scenario == "write-copy" {
					let sent = socket.sent.object![0].object!
					try requireBrowserFixture(sent[0].number == 1 && sent[1].number == 2, "Owned send bytes")
				}
				host.release(id); host.release(id); checks += 1
			}
			for fetching in [false, true] {
				fixture.mode = .string("timeout"); fixture.response = .string("pending")
				try await withThrowingTaskGroup(of: Void.self) { group in
					group.addTask { @MainActor @Sendable in
						try await rejects("timed out") {
							if fetching {
								_ = try await host.fetchText("https://fixture.invalid/key")
							} else {
								_ = try await host.open("wss://fixture.invalid/derp", subprotocol: "derp")
							}
						}
					}
					group.addTask {
						_ = await clock.waitForSleepers(1)
						await clock.advance(by: .seconds(15))
					}
					try await group.waitForAll()
				}
				checks += 1
			}
			fixture.mode = .string("open"); fixture.response = .string("ok")
			let idle = try await host.open("wss://fixture.invalid/derp", subprotocol: "derp")
			for abort in [false, true] {
				try await withThrowingTaskGroup(of: Void.self) { group in
					group.addTask { @MainActor @Sendable in
						if abort {
							try await rejects("aborted") { _ = try await host.read(idle, maximum: 1, idle: true) }
						} else {
							try await requireBrowserFixture(
								host.read(idle, maximum: 1, idle: true) == [7],
								"Idle read bytes"
							)
						}
					}
					group.addTask { @MainActor @Sendable in
						for _ in 0..<10_000 {
							if host.pendingReadCount == 1 { break }
							await Task.yield()
						}
						try requireBrowserFixture(host.pendingReadCount == 1, "Idle reader did not start")
						await clock.advance(by: .seconds(120))
						let sleepers = await clock.pendingSleepCount
						try requireBrowserFixture(
							sleepers == 0 && host.pendingReadCount == 1,
							"Idle read installed a deadline"
						)
						if abort { host.release(idle) } else { _ = fixture.socket.object!.message!([7]) }
					}
					try await group.waitForAll()
				}
			}
			checks += 1
			fixture.mode = .string("timeout"); fixture.response = .string("pending")
			try await withThrowingTaskGroup(of: Void.self) { group in
				group.addTask { @MainActor @Sendable in
					try await rejects("aborted") {
						_ = try await host.open("wss://fixture.invalid/derp", subprotocol: "derp")
					}
				}
				group.addTask { @MainActor @Sendable in
					try await rejects("stopped or resumed") {
						_ = try await host.fetchText("https://fixture.invalid/key")
					}
				}
				group.addTask { @MainActor @Sendable in
					_ = await clock.waitForSleepers(2)
					host.cancelPendingOperations()
				}
				try await group.waitForAll()
			}
			fixture.mode = .string("open"); fixture.response = .string("ok")
			try await host.release(host.open("wss://fixture.invalid/derp", subprotocol: "derp"))
			checks += 1
			try requireBrowserFixture(host.resourceCount == 0 && host.pendingFetchCount == 0, "Host resources retained")
			let sleepers = await clock.pendingSleepCount
			try requireBrowserFixture(sleepers == 0, "Host clock sleepers retained")
			return checks
		} catch let error as JSException { throw error } catch {
			throw JSException(message: "Swift host checks: \(error)")
		}
	}

	private static func rejects(
		_ text: String,
		_ operation: @MainActor @Sendable () async throws(any Error) -> Void
	) async throws(JSException) {
		do { try await operation() } catch {
			let thrown = (error as? JSException)?.thrownValue.object
			// Error names are standardized; native TextDecoder messages vary by engine.
			let message =
				thrown.map { "\($0.name.string ?? "Error"): \($0.message.string ?? "")" } ?? String(describing: error)
			try requireBrowserFixture(
				message.contains(text),
				"Wrong transport error (expected \(text)): \(message)"
			)
			return
		}
		throw JSException(message: "Missing transport error: \(text)")
	}
}
