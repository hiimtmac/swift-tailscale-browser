// Copyright (c) Tailscale Inc & AUTHORS
// SPDX-License-Identifier: BSD-3-Clause

#if canImport(TailscaleBrowserSupport)
	// Re-export normal API members so importing TailscaleBrowser is sufficient
	// under MemberImportVisibility. Host implementation SPI stays opt-in.
	@_exported public import TailscaleBrowserSupport

	public typealias BrowserAddressFamily = TailscaleBrowserSupport.BrowserAddressFamily
	public typealias BrowserClientError = TailscaleBrowserSupport.BrowserClientError
	public typealias BrowserConfiguration = TailscaleBrowserSupport.BrowserConfiguration
	public typealias BrowserHTTPHeader = TailscaleBrowserSupport.BrowserHTTPHeader
	public typealias BrowserHTTPMethod = TailscaleBrowserSupport.BrowserHTTPMethod
	public typealias BrowserHTTPResponse = TailscaleBrowserSupport.BrowserHTTPResponse
	public typealias BrowserHTTPResponseHead = TailscaleBrowserSupport.BrowserHTTPResponseHead
	public typealias BrowserConnection = TailscaleBrowserSupport.BrowserConnection
	public typealias BrowserNode = TailscaleBrowserSupport.BrowserNode
	public typealias BrowserTCPConnection = TailscaleBrowserSupport.BrowserTCPConnection
	public typealias BrowserTCPReader = TailscaleBrowserSupport.BrowserTCPReader
	public typealias BrowserTCPWriter = TailscaleBrowserSupport.BrowserTCPWriter

#endif
