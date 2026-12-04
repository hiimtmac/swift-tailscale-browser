// swift-tools-version: 6.4
// swift-format-ignore-file

import PackageDescription

// Platforms whose Swift runtime ships with the OS. Their package floor is 26, so
// Apple 27 standard-library APIs come from the Compatibility substitutes.
let applePlatforms: [Platform] = [.macOS, .macCatalyst, .iOS, .tvOS, .watchOS, .visionOS]

// APPLE_26_SUBSTITUTES selects Apple 26-compatible spellings where native Swift 6.4
// code needs Apple 27; other platforms compile the native code unchanged.
let languageSettings: [SwiftSetting] = [
	.strictMemorySafety(),
	.enableExperimentalFeature("Lifetimes"),
	.enableUpcomingFeature("ExistentialAny"),
	.enableUpcomingFeature("InternalImportsByDefault"),
	.enableUpcomingFeature("MemberImportVisibility"),
	.enableUpcomingFeature("ImmutableWeakCaptures"),
	.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
	.enableUpcomingFeature("InferIsolatedConformances"),
	.define("APPLE_26_SUBSTITUTES", .when(platforms: applePlatforms)),
]

// Sibling swift-tailscale packages resolve from GitHub. The monorepo sets
// TAILSCALE_LOCAL_DEPS to build their working copies instead.
extension Package.Dependency {
	static func sibling(_ name: String) -> Package.Dependency {
		Context.environment["TAILSCALE_LOCAL_DEPS"] == nil
			? .package(url: "https://github.com/hiimtmac/\(name).git", branch: "main")
			: .package(path: "../\(name)")
	}
}

let package = Package(
	name: "swift-tailscale-browser",
	platforms: [
		.macOS(.v26),
		.iOS(.v26),
		.tvOS(.v26),
		.watchOS(.v26),
		.visionOS(.v26),
	],
	products: [
		.library(name: "TailscaleBrowser", targets: ["TailscaleBrowser"])
	],
	dependencies: [
		.sibling("swift-tailscale"),
		.package(url: "https://github.com/apple/swift-docc-plugin.git", from: "1.4.3"),
		.package(url: "https://github.com/swiftwasm/JavaScriptKit.git", .upToNextMinor(from: "0.63.0")),
	],
	targets: [
		.target(
			name: "TailscaleBrowser",
			dependencies: [
				.product(name: "JavaScriptEventLoop", package: "JavaScriptKit"),
				.product(name: "JavaScriptKit", package: "JavaScriptKit"),
				.product(name: "_TailscaleBrowserSupport", package: "swift-tailscale"),
			],
			swiftSettings: languageSettings
		)
	],
	swiftLanguageModes: [.v6]
)
