// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import JavaScriptKit
import Keys

private func benchmarkPeer(_ index: Int) -> Control::Node {
	var bytes = InlineArray<32, UInt8>(repeating: 0)
	bytes[0] = UInt8(truncatingIfNeeded: index)
	bytes[1] = UInt8(index >> 8)
	var peer = Control::Node()
	peer.id = Int64(index + 1)
	peer.key = NodePublicKey(bytes: bytes)
	return peer
}

/// Measures the directory operation used for each outgoing relay packet. The
/// rebuild measurement includes the first key lookup to consume each directory.
@JS
func benchmarkBrowserPeers(_ count: Int, _ lookups: Int, _ rebuilds: Int) -> String {
	guard (1...4096).contains(count), (1...1_000_000).contains(lookups), (1...10_000).contains(rebuilds) else {
		return "invalid workload"
	}
	var peers: [Int64: Control::Node] = [:]
	var keys: [NodePublicKey] = []
	for index in 0..<count {
		let peer = benchmarkPeer(index)
		peers[peer.id] = peer
		keys.append(peer.key)
	}
	let snapshot = NetmapSnapshot(peers: peers)
	let directory = BrowserPeerDirectory(snapshot: snapshot)
	let clock = ContinuousClock()
	var sum: Int64 = 0
	let lookupTime = clock.measure {
		for index in 0..<lookups { sum += directory.peer(for: keys[index % count])?.id ?? 0 }
	}
	var rebuildSum: Int64 = 0
	let rebuildTime = clock.measure {
		for index in 0..<rebuilds { rebuildSum += rebuildAndLookup(snapshot, key: keys[index % count]) }
	}
	func expected(_ operations: Int) -> Int64 {
		let rounds = operations / count
		let tail = operations % count
		return Int64(rounds) * Int64(count * (count + 1) / 2) + Int64(tail * (tail + 1) / 2)
	}
	guard sum == expected(lookups), rebuildSum == expected(rebuilds) else { return "incorrect lookup" }
	return "\(lookupTime), \(rebuildTime)"
}

@inline(never)
private func rebuildAndLookup(_ snapshot: NetmapSnapshot, key: NodePublicKey) -> Int64 {
	BrowserPeerDirectory(snapshot: snapshot).peer(for: key)?.id ?? 0
}

/// Map used at the forwarding boundary of an encrypted HTTPS fixture. Keep
/// the pre-index lookup from 17261714 here for a matched in-browser comparison.
struct BrowserBenchmarkPeerMap {
	let count: Int
	let indexed: Bool

	func lookup(including peer: Control::Node) -> (NodePublicKey) -> Control::Node? {
		var peers = [peer.id: peer]
		for index in 2..<(count + 1) {
			let other = benchmarkPeer(index)
			peers[other.id] = other
		}
		let snapshot = NetmapSnapshot(peers: peers)
		if indexed {
			let directory = BrowserPeerDirectory(snapshot: snapshot)
			return directory.peer(for:)
		}
		return { key in
			var keys = Set<NodePublicKey>()
			return snapshot.peers.keys.sorted().compactMap { snapshot.peers[$0] }
				.filter { !$0.expired && !$0.isJailed && keys.insert($0.key).inserted }
				.first { $0.key == key }
		}
	}
}

@JS @MainActor
func benchmarkBrowserPacketTransfer(_ peers: Int, _ indexed: Bool) async throws(JSException) -> String {
	guard peers == 8 || peers == 512 else { throw JSException(message: "Expected 8 or 512 peers") }
	return try await runBrowserTCPFixture(
		secure: true,
		peerMap: BrowserBenchmarkPeerMap(count: peers, indexed: indexed)
	)
}
