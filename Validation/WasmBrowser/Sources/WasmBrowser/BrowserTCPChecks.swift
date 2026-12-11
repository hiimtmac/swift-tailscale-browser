// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import BART
import Control
import Dataplane
import DERP
import JavaScriptKit
import Keys
import Netstack
import PacketFilter
import Transport
import Tunnel

// The native TCPAsyncTests structured runner, with a real WireGuard link in
// place of PacketPipe. No browser/native socket carries the plaintext HTTP.
@MainActor
private final class BrowserEncryptedTestLink {
	let first: BrowserPacketEngine<ContinuousClock>
	let second: BrowserPacketEngine<ContinuousClock>
	let firstKey: NodePublicKey
	let secondKey: NodePublicKey
	let firstStack: UserspaceStack
	let secondStack: UserspaceStack
	let lookupFromFirst: ((NodePublicKey) -> Control::Node?)?
	let lookupFromSecond: ((NodePublicKey) -> Control::Node?)?
	var firstPackets = 0
	var secondPackets = 0
	var relayPackets = 0

	init(
		firstStack: UserspaceStack,
		secondStack: UserspaceStack,
		ipv6: Bool,
		peerMap: BrowserBenchmarkPeerMap?
	) throws(ControlJSONError) {
		let a = NodePrivateKey(), b = NodePrivateKey()
		let pa = a.publicKey, pb = b.publicKey
		firstKey = pa
		secondKey = pb
		first = BrowserPacketEngine(key: a, clock: ContinuousClock())
		second = BrowserPacketEngine(key: b, clock: ContinuousClock())
		var local = Node(), remote = Node()
		local.id = 1; local.stableId = "first"; local.key = pa
		local.addresses = try [IPPrefixText(ipv6 ? "fd7a:115c:a1e0::1/128" : "100.64.0.1/32")]
		remote.id = 2; remote.stableId = "second"; remote.key = pb
		remote.addresses = try [IPPrefixText(ipv6 ? "fd7a:115c:a1e0::2/128" : "100.64.0.2/32")]
		var filter = MapFilter()
		let all = IPPrefix(ipv6 ? .v6(InlineArray(repeating: 0)) : .v4([0, 0, 0, 0]), length: 0)
		filter.insert(
			"test TCP",
			rules: [
				Rule(
					src: SrcMatch(pfxs: [all]),
					protos: [.tcp],
					dst: [DstMatch(ports: PortRange(first: 0, last: 65_535), ips: [all])]
				)
			]
		)
		first.apply(NetmapSnapshot(node: local, peers: [2: remote], packetFilter: filter))
		second.apply(NetmapSnapshot(node: remote, peers: [1: local], packetFilter: filter))
		lookupFromFirst = peerMap?.lookup(including: remote)
		lookupFromSecond = peerMap?.lookup(including: local)
		self.firstStack = firstStack
		self.secondStack = secondStack
	}

	func forward(_ packets: consuming UniqueArray<Packet>, fromFirst: Bool) async throws(NetstackError) {
		let time = Duration.seconds(1_790_000_000)
		let output =
			fromFirst
			? first.outbound(packets, unixTime: time)
			: second.outbound(packets, unixTime: time)
		var toSecond = fromFirst ? output.relay : []
		var toFirst = fromFirst ? [] : output.relay
		var localFirst = UniqueArray<Packet>(), localSecond = UniqueArray<Packet>()
		for _ in 0..<64 {
			if toFirst.isEmpty, toSecond.isEmpty {
				firstPackets += localFirst.count
				secondPackets += localSecond.count
				try await firstStack.send(localFirst)
				try await secondStack.send(localSecond)
				return
			}
			let outgoingSecond = toSecond
			toSecond = []
			for packet in outgoingSecond {
				guard packet.peer == secondKey else { throw .connectionReset }
				if let lookupFromFirst, lookupFromFirst(packet.peer)?.key != secondKey { throw .connectionReset }
				var received = second.inbound(packet.bytes, source: firstKey, unixTime: time)
				toFirst += received.relay
				for index in received.local.indices { localSecond.append(Packet.take(from: &received.local[index])) }
			}
			let outgoingFirst = toFirst
			toFirst = []
			for packet in outgoingFirst {
				guard packet.peer == firstKey else { throw .connectionReset }
				if let lookupFromSecond, lookupFromSecond(packet.peer)?.key != firstKey { throw .connectionReset }
				var received = first.inbound(packet.bytes, source: secondKey, unixTime: time)
				toSecond += received.relay
				for index in received.local.indices { localFirst.append(Packet.take(from: &received.local[index])) }
			}
			relayPackets += outgoingFirst.count + outgoingSecond.count
		}
		throw .bufferFull
	}
}

private func browserTCPSend(_ bytes: [UInt8], via sender: TCPStreamSender) async throws(NetstackError) {
	var offset = 0
	while offset < bytes.count { offset += try await sender.send(bytes, from: offset) }
}

@JS @MainActor
func runBrowserTCP() async throws(JSException) -> String {
	try await runBrowserTCPFixture(secure: false)
}

@MainActor
func runBrowserTCPFixture(
	secure: Bool,
	ipv6: Bool = false,
	earlyResponse: Bool = false,
	peerMap: BrowserBenchmarkPeerMap? = nil
) async throws(JSException) -> String {
	JSObject.global.browserTCPFixtureStage = .string("starting")
	#if !BROWSER_TLS_PROBE
		if secure { throw JSException(message: "TLS experiment is not enabled") }
	#endif
	let first = UserspaceStack(), second = UserspaceStack()
	let port: UInt16 = secure ? 443 : 80
	let a = try! IPAddressText(ipv6 ? "fd7a:115c:a1e0::1" : "100.64.0.1")
	let b = try! IPAddressText(ipv6 ? "fd7a:115c:a1e0::2" : "100.64.0.2")
	var request = Array(
		"POST /api/count HTTP/1.1\r\nHost: counter.test\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8
	)
	var response = Array("HTTP/1.1 200 OK\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"count\":1}".utf8)

	#if BROWSER_HTTP2_PROBE && BROWSER_TLS_PROBE
		if secure {
			let framing = earlyResponse ? "content-length: 1000000" : "transfer-encoding: chunked"
			let body = earlyResponse ? "" : "8\r\nuploaded\r\n0\r\n\r\n"
			request = Array(
				"POST /api/count HTTP/1.1\r\nhost: counter.test\r\nconnection: close\r\nAuthorization: Bearer fixture\r\n\(framing)\r\n\r\n\(body)"
					.utf8
			)
			response =
				Array(
					"HTTP/1.1 \(earlyResponse ? "413 Content Too Large" : "200 OK")\r\nContent-Length: 196608\r\nConnection: close\r\n\r\n"
						.utf8
				) + Array(repeating: 65, count: 196_608)
		}
	#endif
	let expectedRequest = request, expectedResponse = response
	do {
		let link = try BrowserEncryptedTestLink(firstStack: first, secondStack: second, ipv6: ipv6, peerMap: peerMap)
		try await withThrowingTaskGroup(of: Int.self) { group in
			for stack in [first, second] {
				group.addTask {
					do throws(NetstackError) { try await stack.run(clock: ContinuousClock()) } catch {
						guard error == .cancelled || error == .closed else { throw error }
					}
					return 0
				}
			}
			do {
				try await first.setAddresses([a.address])
				try await second.setAddresses([b.address])
				for (stack, fromFirst) in [(first, true), (second, false)] {
					group.addTask {
						do throws(NetstackError) {
							while let packets = try await stack.receive() {
								try await link.forward(packets, fromFirst: fromFirst)
							}
						} catch { guard error == .cancelled || error == .closed else { throw error } }
						return 0
					}
				}
				let listener = try await second.openTCPListener(at: TCPEndpoint(address: b.address, port: port))
				let acceptor = listener.acceptor
				group.addTask {
					try await acceptor.withConnection { stream throws(NetstackError) in
						#if BROWSER_TLS_PROBE
							if secure {
								do {
									try await BrowserTLSStream.serve(
										request: expectedRequest,
										response: expectedResponse,
										sender: stream.sender,
										receiver: stream.receiver
									)
								} catch { throw .connectionReset }
								return
							}
						#endif
						var received: [UInt8] = []
						while let bytes = try await stream.receiveBytes(maximumLength: 7) {
							received += bytes
							guard received.count <= 1024 else { throw .bufferFull }
						}
						guard received == expectedRequest else { throw .connectionReset }
						try await browserTCPSend(expectedResponse, via: stream.sender)
						try await stream.finishSending()
					}
					return 0
				}
				group.addTask {
					let stream = try await first.openTCPConnection(
						fromAddress: a.address,
						to: TCPEndpoint(address: b.address, port: port)
					)
					do {
						#if BROWSER_TLS_PROBE
							if secure {
								#if BROWSER_HTTP2_PROBE
									let sink = await BrowserStreamingFixture(early: earlyResponse)
									let head = try await BrowserHTTPSClient.stream(
										hostname: "counter.test",
										port: 443,
										method: .post,
										path: "/api/count",
										// Caller headers precede the client's framing field.
										headers: [.init(name: "Authorization", value: "Bearer fixture")],
										bodyLength: earlyResponse ? 1_000_000 : nil,
										nextBodyChunk: { try await sink.next() },
										peer: b,
										sender: stream.sender,
										receiver: stream.receiver,
										clock: BrowserClock(),
										trustRoots: [TLSFixture.certificate],
										receiveHead: { _ in },
										receiveBody: { try await sink.receive($0) }
									)
									try await sink.check(status: head.status)
									guard
										head.headers.contains(where: {
											$0.name.lowercased() == "content-length" && $0.value == "196608"
										})
									else { throw NetstackError.connectionReset }
								#else
									try await BrowserTLSStream.fetch(
										request: expectedRequest,
										response: expectedResponse,
										sender: stream.sender,
										receiver: stream.receiver
									)
								#endif
								await stream.close()
								return 1
							}
						#endif
						try await browserTCPSend(expectedRequest, via: stream.sender)
						try await stream.finishSending()
						var received: [UInt8] = []
						while let bytes = try await stream.receiveBytes(maximumLength: 13) {
							received += bytes
							guard received.count <= 1024 else { throw NetstackError.bufferFull }
						}
						guard received == expectedResponse else { throw NetstackError.connectionReset }
						await stream.close()
						return 1
					} catch { await stream.close(); throw error }
				}
				group.addTask {
					try await ContinuousClock().sleep(for: .seconds(15))
					await MainActor.run { JSObject.global.browserTCPFixtureStage = .string("watchdog fired") }
					throw NetstackError.connectionReset
				}
				while let value = try await group.next() { if value == 1 { break } }
				try await listener.close()
				await first.close()
				await second.close()
				group.cancelAll()
				// Drain every child; cancellation of the watchdog is expected.
				while !group.isEmpty { do { _ = try await group.next() } catch is CancellationError {} }
			} catch {
				JSObject.global.browserTCPFixtureStage = .string("closing after failure")
				await first.close()
				await second.close()
				group.cancelAll()
				throw error
			}
		}
		JSObject.global.browserTCPFixtureStage = .string("complete")
		let receivedFirst = link.firstPackets
		let receivedSecond = link.secondPackets
		try requireBrowserFixture(
			receivedFirst >= 2 && receivedSecond >= 2,
			"TCP did not cross WireGuard in both directions"
		)
		return
			"{\"status\":200,\"tls\":\(secure),\"firstPackets\":\(receivedFirst),\"secondPackets\":\(receivedSecond),\"relayPackets\":\(link.relayPackets)}"
	} catch { throw JSException(message: "Browser encrypted TCP/HTTP checks failed: \(error)") }
}

#if BROWSER_HTTP2_PROBE && BROWSER_TLS_PROBE
	@MainActor
	private final class BrowserStreamingFixture {
		let early: Bool
		var produced = 0
		var received = 0
		init(early: Bool) { self.early = early }
		func next() async throws(any Error) -> [UInt8]? {
			produced += 1
			if early {
				// A final response must cancel a suspended upload producer.
				try await ContinuousClock().sleep(for: .seconds(60))
				throw BrowserClientError.timedOut
			}
			return produced == 1 ? Array("uploaded".utf8) : nil
		}
		func receive(_ bytes: [UInt8]) async throws(any Error) {
			try requireBrowserFixture(
				!bytes.isEmpty && bytes.count <= 65_536 && bytes.allSatisfy { $0 == 65 },
				"Streaming bytes differ"
			)
			received += bytes.count
			// Slow consumers must backpressure rather than overflow the collector.
			if JSObject.global.browserMeasureFast.boolean != true {
				try await ContinuousClock().sleep(for: .milliseconds(1))
			}
		}
		func check(status: Int) throws(JSException) {
			try requireBrowserFixture(
				received == 196_608 && status == (early ? 413 : 200),
				"Streaming response incomplete"
			)
			try requireBrowserFixture(produced == (early ? 1 : 2), "Upload producer repeated")
		}
	}
#endif
