// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import Transport
#if BROWSER_TLS_PROBE && BROWSER_HTTP2_PROBE
	import JavaScriptKit
	import Serialization
	import SerializationJSON

	@JSONSerializable @JSONDeserializable
	private struct BrowserCounterReply { let count: Int }

	@MainActor
	private func postCounter(
		_ node: BrowserNode,
		hostname: String,
		family: BrowserAddressFamily
	) async throws(any Error) -> Int {
		let reply = try await node.request(to: hostname, addressFamily: family, method: .post, path: "/api/count")
		try requireBrowserFixture(reply.status == 200, "Unexpected counter status")
		let value = try JSONDeserializer().deserialize(BrowserCounterReply.self, from: reply.body.span.bytes)
		try requireBrowserFixture(value.count > 0, "Invalid counter")
		return value.count
	}

	@MainActor
	private final class BrowserLiveState {
		var stage = "connecting"
		var runs = 0
		var entered = false
		let changed = BrowserStateSignal()

		func waitUntilEntered() async throws(any Error) -> Bool {
			while !entered { try Task.checkCancellation(); await changed.wait() }
			return true
		}
	}

	@JS @MainActor
	func runBrowserTailnetCounter(_ authKey: String, _ hostname: String) async throws(JSException) -> String {
		let state = BrowserLiveState()
		do {
			return try await BrowserClient.withNode(
				authKey: authKey,
				configuration: BrowserConfiguration(maximumConnections: 2)
			) { node in
				state.runs += 1
				state.stage = "admission"
				// Reserve both slots with real TCP connections. A third must be
				// rejected before allocating another stream or starting a handshake.
				try await node.withTCPConnection(to: hostname, port: 443) { _ in
					try await node.withTCPConnection(to: hostname, port: 443) { _ in
						do {
							try await node.withTCPConnection(to: hostname, port: 443) { _ in }
							throw JSException(message: "Connection limit was not enforced")
						} catch BrowserClientError.connectionLimit {}
					}
				}
				state.stage = "cancellation"
				// Cancel a blocked reader and verify its unique connection is joined
				// and removed before reusing the node for application requests.
				try await withThrowingTaskGroup(of: Bool.self) { group in
					defer { group.cancelAll() }
					group.addTask {
						try await node.withTCPConnection(to: hostname, port: 443) { stream in
							state.entered = true; state.changed.pulse()
							do { _ = try await stream.receiver.receive(); return false } catch BrowserClientError
								.cancelled
							{ return true }
						}
					}
					group.addTask { try await state.waitUntilEntered() }
					try await requireBrowserFixture(group.next() == true, "TCP reader setup failed")
					group.cancelAll()
					try await requireBrowserFixture(group.next() == true, "TCP cancellation failed")
				}
				try requireBrowserFixture(node.session.destinations.isEmpty, "Cancelled connection retained")
				state.stage = "concurrent HTTPS"
				let counts = try await withThrowingTaskGroup(of: Int.self) { group in
					group.addTask { try await postCounter(node, hostname: hostname, family: .ipv4) }
					group.addTask { try await postCounter(node, hostname: hostname, family: .ipv6) }
					var counts: [Int] = []
					for try await count in group { counts.append(count) }
					return counts.sorted()
				}
				try requireBrowserFixture(
					counts.count == 2 && counts[1] == counts[0] + 1,
					"Concurrent counter operations repeated or lost"
				)
				try requireBrowserFixture(state.runs == 1, "Application operation replayed")
				let id = node.nodeID, created = node.session.identityCreated
				return
					"{\"nodeID\":\(id),\"created\":\(created),\"first\":\(counts[0]),\"second\":\(counts[1]),\"concurrentIPv4IPv6\":true,\"admission\":true,\"cancellation\":true}"
			}
		} catch {
			let reason = (error as? BrowserClientError).map { String(describing: $0) } ?? "operation failed"
			throw JSException(
				message: "Registered browser tailnet counter check failed during \(state.stage): \(reason)"
			)
		}
	}
#endif
