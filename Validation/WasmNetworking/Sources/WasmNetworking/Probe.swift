// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import JavaScriptEventLoop
import JavaScriptKit

// Explicit Promise waiting preserves the caller's actor isolation. Host resources
// are handles; no Wasm pointer or borrowed buffer survives a suspension.
@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func connectTCP(_ port: Int) throws(JSException) -> JSObject

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func writeTCP(_ handle: Int, _ bytes: JSUint8Array) throws(JSException) -> JSObject

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func readTCP(_ handle: Int, _ maximum: Int) throws(JSException) -> JSObject

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func endTCP(_ handle: Int) throws(JSException) -> JSObject

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func openUDP() throws(JSException) -> JSObject

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func sendUDP(_ handle: Int, _ port: Int, _ bytes: JSUint8Array) throws(JSException) -> JSObject

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func receiveUDP(_ handle: Int) throws(JSException) -> JSObject

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func closeSocket(_ handle: Int) throws(JSException)

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func failSynchronously() throws(JSException)

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func failAsynchronously() throws(JSException) -> JSObject

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func asyncIdentity(_ value: Int) async throws(JSException) -> Int

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func rejectSynchronously() async throws(JSException)

@JSFunction(from: .snippet("/JavaScript/transport.mjs"))
func rejectAsynchronously() async throws(JSException) -> Int

@MainActor
func require(_ condition: Bool, _ message: String) throws(JSException) {
	if !condition { throw JSException(message: message) }
}

@MainActor
func wait(_ object: JSObject) async throws(JSException) -> JSValue {
	guard let promise = JSPromise(object) else {
		throw JSException(message: "Expected a Promise")
	}
	return try await promise.value()
}

@MainActor
func binary(_ value: JSValue) throws(JSException) -> JSUint8Array {
	guard let bytes = JSUint8Array.construct(from: value) else {
		throw JSException(message: "Expected Uint8Array")
	}
	return bytes
}

@MainActor
func socketHandle(_ value: JSValue) throws(JSException) -> Int {
	guard let number = value.number, let handle = Int(exactly: number) else {
		throw JSException(message: "Expected socket handle")
	}
	return handle
}

@MainActor
func payload(_ count: Int) -> JSUint8Array {
	// Safe, owned JavaScript storage; intentionally includes NUL and high bytes.
	JSUint8Array((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) })
}

@JS @MainActor
func runProbe(_ tcpPort: Int, _ udpPort: Int, _ refusedPort: Int) async throws(JSException) -> Int {
	let identity = try await asyncIdentity(42)
	try require(identity == 42, "Async import mismatch")
	var checks = 1
	let tcp = try await socketHandle(wait(connectTCP(tcpPort)))
	defer { try? closeSocket(tcp) }
	for size in [0, 1, 255, 4096, 65536] {
		let bytes = payload(size)
		_ = try await wait(writeTCP(tcp, bytes))
		var offset = 0
		while offset < size {
			let response = try await binary(wait(readTCP(tcp, min(137, size - offset))))
			try require(response.length > 0, "Premature TCP EOF")
			try require(response.length <= min(137, size - offset), "Read bound exceeded")
			for index in 0..<response.length {
				try require(response[index] == (bytes[offset + index] ^ 0xa5), "TCP byte mismatch")
			}
			offset += response.length
		}
		checks += 1
	}
	_ = try await wait(endTCP(tcp))
	// The fixture sends a trailer only after our write-half closes.
	let trailer: [UInt8] = [0, 255, 72, 65, 76, 70]
	var offset = 0
	while offset < trailer.count {
		let bytes = try await binary(wait(readTCP(tcp, trailer.count - offset)))
		try require(bytes.length > 0, "Missing half-close trailer")
		for index in 0..<bytes.length {
			try require(bytes[index] == trailer[offset + index], "Half-close trailer mismatch")
		}
		offset += bytes.length
	}
	let eof = try await binary(wait(readTCP(tcp, 1)))
	try require(eof.length == 0, "Missing TCP EOF")
	checks += 1

	let udp = try await socketHandle(wait(openUDP()))
	defer { try? closeSocket(udp) }
	for size in [0, 1, 64, 1200, 4096] {
		let bytes = payload(size)
		_ = try await wait(sendUDP(udp, udpPort, bytes))
		let response = try await binary(wait(receiveUDP(udp)))
		try require(response.length == size, "UDP message boundary lost")
		for index in 0..<size {
			try require(response[index] == (bytes[index] ^ 0x5a), "UDP byte mismatch")
		}
		checks += 1
	}

	// Explicit host abort must reject a receive already waiting in the host.
	// This does not claim automatic Swift Task cancellation integration.
	let pending = try receiveUDP(udp)
	try closeSocket(udp)
	do throws(JSException) {
		_ = try await wait(pending)
		throw JSException(message: "Aborted receive resolved")
	} catch {
		try require(error.thrownValue.object?["message"].string == "Socket aborted", "Wrong abort error")
	}
	checks += 1
	do throws(JSException) {
		_ = try await wait(connectTCP(refusedPort))
		throw JSException(message: "Refused connection succeeded")
	} catch {
		try require(error.thrownValue.object?["code"].string == "ECONNREFUSED", "Wrong connection error")
	}
	checks += 1
	do throws(JSException) {
		try await rejectSynchronously()
		throw JSException(message: "Synchronous failure succeeded")
	} catch {
		try require(error.thrownValue.object?["message"].string == "SyncFailure", "Wrong sync error")
	}
	checks += 1
	do throws(JSException) {
		_ = try await rejectAsynchronously()
		throw JSException(message: "Asynchronous failure succeeded")
	} catch {
		try require(error.thrownValue.object?["message"].string == "AsyncFailure", "Wrong async error")
	}
	return checks + 1
}

// Retained contrary evidence: a synchronous imported throw followed by another
// synchronous imported call produced a stale JS reference in ordinary release
// Wasm. Run separately; do not relabel async-import success as fixing this path.
@JS @MainActor
func runSynchronousExceptionRegression() async throws(JSException) -> Int {
	do throws(JSException) {
		try failSynchronously()
		throw JSException(message: "Synchronous failure succeeded")
	} catch {
		try require(error.thrownValue.object?["message"].string == "SyncFailure", "Wrong sync error")
	}
	do throws(JSException) {
		_ = try await wait(failAsynchronously())
		throw JSException(message: "Asynchronous failure succeeded")
	} catch {
		try require(error.thrownValue.object?["message"].string == "AsyncFailure", "Wrong async error")
	}
	return 2
}

@main
enum ProbeMain {
	static func main() {
		JavaScriptEventLoop.installGlobalExecutor()
	}
}
