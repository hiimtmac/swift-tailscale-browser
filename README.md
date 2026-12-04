# swift-tailscale-browser

Enroll a browser node and make HTTPS requests over tailnet relays. Use the Swift 6.4 Wasm SDK, JavaScriptKit, and the reviewed NIOSSL fork and mirror. [Getting started](Sources/TailscaleBrowser/TailscaleBrowser.docc/BrowserGettingStarted.md).

## Pin a revision

This package has no tagged releases, and unlike the other swift-tailscale packages it should not be followed from `main`. Your application must pin and mirror the reviewed NIOSSL fork itself, so the adapter and the fork have to move together. Depend on the exact commit you tested:

```swift
.package(url: "https://github.com/hiimtmac/swift-tailscale-browser.git", revision: "<commit>"),
```

Then pin the providers at the revisions in that commit's [provider setup](Sources/TailscaleBrowser/TailscaleBrowser.docc/BrowserProviderSetup.md#require-the-providers) and configure its mirror. To update, move the adapter revision and the provider pins in one change and resolve again.

## Documentation

The documentation targets pass `--wasi` to build the browser symbol graphs with the Swift 6.4.3 Wasm SDK and convert them to a DocC archive. Set `SWIFT_WASM_SDKS_PATH` to your installed SDK directory. [Provider setup](Sources/TailscaleBrowser/TailscaleBrowser.docc/BrowserProviderSetup.md).
