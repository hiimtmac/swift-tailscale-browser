// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Wire

enum ChecksumProbeError: Error { case failed }

@main enum ChecksumProbe {
	static func main() throws(ChecksumProbeError) {
		var checks = 0
		// Same boundary/alignment contract as ChecksumSwiftTests.nativeOrder,
		// executed on the actual 32-bit target. Include TCP/TLS record sizes.
		for length in [0, 1, 2, 7, 8, 191, 192, 193, 255, 256, 257, 1239, 1240, 1500, 1501, 16_384, 65_535] {
			for pattern in 0..<3 {
				let bytes = (0..<(length + 4)).map { index in
					pattern == 0 ? UInt8(0) : pattern == 1 ? UInt8(255) : UInt8(truncatingIfNeeded: index &* 17 &+ 31)
				}
				for offset in 0..<4 {
					let input = bytes.span.extracting(offset..<(offset + length))
					var expected: UInt64 = 0
					for position in stride(from: 0, to: length, by: 2) {
						expected += UInt64(input[position]) << 8
						if position + 1 < length { expected += UInt64(input[position + 1]) }
					}
					while expected >> 16 != 0 { expected = (expected & 0xffff) + (expected >> 16) }
					var sum = Sum16BitWords()
					sum.addPayload(input)
					guard sum.onesComplement == ~UInt16(expected) else { throw .failed }
					checks += 1
				}
			}
		}
		print("PASS: \(checks) payload checksum length/alignment/pattern checks; Int.bitWidth=\(Int.bitWidth)")
	}
}
