// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import CryptoPrimitives
import Dataplane
import DERP
import JavaScriptKit
import Keys
import Transport

private enum BrowserCryptoFailure: Error {
	case check(String)
}

// Execute the retained project/reference vectors against the actual production
// modules in the browser. These checks never return or log private key material.
private enum BrowserCryptoChecks {
	static func require(
		_ condition: Bool,
		_ message: String
	) throws(BrowserCryptoFailure) {
		guard condition else { throw .check(message) }
	}

	static func bytes<let count: Int>(
		_ text: String
	) throws(BrowserCryptoFailure) -> InlineArray<count, UInt8> {
		let hex = Array(text.utf8)
		try require(hex.count == count * 2, "Invalid fixture length")
		func digit(_ byte: UInt8) throws(BrowserCryptoFailure) -> UInt8 {
			switch byte {
			case 48...57: byte - 48
			case 97...102: byte - 87
			default: throw .check("Invalid fixture hex")
			}
		}
		return try InlineArray { index throws(BrowserCryptoFailure) in
			try digit(hex[index * 2]) * 16 + digit(hex[index * 2 + 1])
		}
	}

	static func agreement() throws(BrowserCryptoFailure) {
		do {
			let alice = try NodePrivateKey(text: "privkey:" + RFC7748.alicePrivate)
			let bob = try NodePrivateKey(text: "privkey:" + RFC7748.bobPrivate)
			try require(alice.publicKey == NodePublicKey(text: "nodekey:" + RFC7748.alicePublic), "Alice public key")
			try require(bob.publicKey == NodePublicKey(text: "nodekey:" + RFC7748.bobPublic), "Bob public key")
			let expected = try NodePublicKey(text: "nodekey:" + RFC7748.shared)
			let left = try alice.sharedSecret(with: bob.publicKey)
			let right = try bob.sharedSecret(with: alice.publicKey)
			try left.withBytes { first throws(BrowserCryptoFailure) in
				try right.withBytes { second throws(BrowserCryptoFailure) in
					for index in 0..<32 {
						try require(first[index] == expected.bytes[index], "RFC7748 shared secret")
						try require(second[index] == first[index], "Agreement symmetry")
					}
				}
			}
		} catch let failure as BrowserCryptoFailure {
			throw failure
		} catch {
			throw .check("agreement failed: \(error)")
		}
	}

	static func lowOrder() throws(BrowserCryptoFailure) {
		do {
			let key = try MachinePrivateKey(text: "privkey:" + RFC7748.alicePrivate)
			for hex in GoLowOrderPoints.hex {
				let canonical = try MachinePublicKey(text: "mkey:" + hex)
				for highBit in [false, true] {
					var raw = canonical.copyBytes()
					if highBit { raw[31] |= 0x80 }
					let peer = MachinePublicKey(bytes: raw)
					var rejected = false
					do {
						_ = try key.sharedSecret(with: peer)
					} catch {
						rejected = error == .invalidPublicKey
					}
					try require(rejected, "Control accepted low-order agreement")
					let nacl = try key.sharedSecretForNaCl(with: peer)
					try nacl.withBytes { shared throws(BrowserCryptoFailure) in
						for byte in shared { try require(byte == 0, "NaCl low-order compatibility") }
					}
				}
			}
		} catch let failure as BrowserCryptoFailure {
			throw failure
		} catch {
			throw .check("lowOrder failed: \(error)")
		}
	}

	static func aeadVector() throws(BrowserCryptoFailure) {
		do {
			let cipher = try ChaCha20Poly1305(key: bytes(RFC8439.key))
			let nonce: InlineArray<12, UInt8> = try bytes(RFC8439.nonce)
			let aad: InlineArray<12, UInt8> = try bytes(RFC8439.aad)
			let expected: InlineArray<114, UInt8> = try bytes(RFC8439.ciphertext)
			let expectedTag: InlineArray<16, UInt8> = try bytes(RFC8439.tag)
			var message = Array(RFC8439.plaintext.utf8)
			let tag = try { () throws(AEADError) -> InlineArray<16, UInt8> in
				var span = message.mutableSpan
				return try cipher.seal(nonce: nonce, authenticating: aad.span, inPlace: &span)
			}()
			for index in 0..<114 { try require(message[index] == expected[index], "RFC8439 ciphertext") }
			for index in 0..<16 { try require(tag[index] == expectedTag[index], "RFC8439 tag") }
			do {
				var span = message.mutableSpan
				try cipher.open(nonce: nonce, authenticating: aad.span, inPlace: &span, tag: tag)
			}
			try require(message == Array(RFC8439.plaintext.utf8), "RFC8439 plaintext")
		} catch let failure as BrowserCryptoFailure {
			throw failure
		} catch {
			throw .check("aeadVector failed: \(error)")
		}
	}

	static func aeadRejection() throws(BrowserCryptoFailure) {
		do {
			let cipher = ChaCha20Poly1305(key: InlineArray { UInt8($0) })
			for count in [0, 1, 63, 64, 65, 1023, 1024, 1025, 4096, 65536] {
				let nonce = InlineArray<12, UInt8> { UInt8(truncatingIfNeeded: count >> (($0 % 4) * 8)) }
				let aad = InlineArray<65, UInt8>(repeating: 7)
				var buffer = [UInt8](repeating: 0xa5, count: count + 2)
				let original = buffer
				let tag = try { () throws(AEADError) -> InlineArray<16, UInt8> in
					var span = buffer.mutableSpan
					var message = span._mutatingExtracting(1..<(count + 1))
					return try cipher.seal(nonce: nonce, authenticating: aad.span, inPlace: &message)
				}()
				try require(buffer.first == 0xa5 && buffer.last == 0xa5, "AEAD wrote outside its slice")
				let ciphertext = buffer
				var invalidTag = tag
				invalidTag[15] ^= 1
				var rejected = false
				do {
					var span = buffer.mutableSpan
					var message = span._mutatingExtracting(1..<(count + 1))
					try cipher.open(nonce: nonce, authenticating: aad.span, inPlace: &message, tag: invalidTag)
				} catch {
					rejected = error == .authenticationFailed
				}
				try require(rejected && buffer == ciphertext, "AEAD rejection changed caller bytes")
				do {
					var span = buffer.mutableSpan
					var message = span._mutatingExtracting(1..<(count + 1))
					try cipher.open(nonce: nonce, authenticating: aad.span, inPlace: &message, tag: tag)
				}
				try require(buffer == original, "AEAD slice round trip")
			}
		} catch let failure as BrowserCryptoFailure {
			throw failure
		} catch {
			throw .check("aeadRejection failed: \(error)")
		}
	}

	static func identityRestore() throws(BrowserCryptoFailure) {
		do {
			let original = NodeState()
			let saved = PersistState(node: original)
			let restored = NodeState(persisted: saved)
			try require(original.machineKeys == restored.machineKeys, "Machine identity changed")
			try require(original.nodeKeys == restored.nodeKeys, "Node identity changed")
			try require(original.networkLockKeys == restored.networkLockKeys, "Network-lock identity changed")
			try require(original.discoKeys != restored.discoKeys, "Discovery key did not rotate")
			let machine = try Export<MachineKeyPair>(text: saved.machineKey.text)
			let node = try Export<NodeKeyPair>(text: saved.nodeKey.text)
			let networkLock = try Export<NetworkLockKeyPair>(text: saved.networkLockKey.text)
			let decoded = PersistState(machineKey: machine, networkLockKey: networkLock, nodeKey: node)
			let fromText = NodeState(persisted: decoded)
			try require(fromText.machineKeys == original.machineKeys, "Machine export round trip")
			try require(fromText.nodeKeys == original.nodeKeys, "Node export round trip")
			try require(fromText.networkLockKeys == original.networkLockKeys, "Network-lock export round trip")
			try require(saved.debugDescription == "PersistState([redacted])", "Identity diagnostics exposed secrets")
		} catch let failure as BrowserCryptoFailure {
			throw failure
		} catch {
			throw .check("identityRestore failed: \(error)")
		}
	}

	static func ownedExport() throws(BrowserCryptoFailure) {
		do {
			let key = try NodePrivateKey(text: "privkey:" + RFC7748.alicePrivate)
			let clone = key.clone()
			var exported = key.copyBytes()
			exported[0] ^= 255
			try require(key.copyBytes()[0] != exported[0], "Export aliases private storage")
			try require(clone.copyBytes()[0] != exported[0], "Export aliases cloned private storage")
		} catch let failure as BrowserCryptoFailure {
			throw failure
		} catch {
			throw .check("ownedExport failed: \(error)")
		}
	}
}

@JS @MainActor
func runBrowserCrypto() async throws(JSException) -> Int {
	do {
		try BrowserCryptoChecks.agreement()
		try BrowserCryptoChecks.lowOrder()
		try BrowserCryptoChecks.aeadVector()
		try BrowserCryptoChecks.aeadRejection()
		try BrowserCryptoChecks.identityRestore()
		try BrowserCryptoChecks.ownedExport()
		return 6
	} catch {
		throw JSException(message: String(describing: error))
	}
}
