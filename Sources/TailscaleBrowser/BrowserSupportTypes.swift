// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	@_spi(BrowserSupport) import TailscaleBrowserSupport

	typealias BrowserClock = TailscaleBrowserSupport.BrowserClock
	typealias BrowserDeadline = TailscaleBrowserSupport.BrowserDeadline
	typealias BrowserProgressDeadline = TailscaleBrowserSupport.BrowserProgressDeadline
	typealias BrowserStateSignal = TailscaleBrowserSupport.BrowserStateSignal
#endif
