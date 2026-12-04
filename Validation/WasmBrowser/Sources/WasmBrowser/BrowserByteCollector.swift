// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

import Control
import Dataplane
import DERP
import NIOCore
import Synchronization
import Transport

final class BrowserByteCollector: ChannelInboundHandler {
	typealias InboundIn = ByteBuffer
	let inbound = Mutex<[ByteBuffer]>([])
	let writable = Mutex<[Bool]>([])

	func channelRead(context: ChannelHandlerContext, data: NIOAny) {
		let bytes = unwrapInboundIn(data)
		inbound.withLock { $0.append(bytes) }
	}

	func channelWritabilityChanged(context: ChannelHandlerContext) {
		writable.withLock { $0.append(context.channel.isWritable) }
		context.fireChannelWritabilityChanged()
	}
}
