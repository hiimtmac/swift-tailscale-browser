// swift-tools-version: 6.4

import PackageDescription
let settings: [SwiftSetting] = [
	.strictMemorySafety(),
	.enableExperimentalFeature("Lifetimes"),
	.enableUpcomingFeature("ExistentialAny"),
	.enableUpcomingFeature("InternalImportsByDefault"),
	.enableUpcomingFeature("MemberImportVisibility"),
	.enableUpcomingFeature("ImmutableWeakCaptures"),
	.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
	.enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
	name: "WasmBrowser",
	dependencies: [
		.package(url: "https://github.com/hiimtmac/swift-serialization.git", exact: "0.1.5"),
		.package(url: "https://github.com/swiftwasm/JavaScriptKit.git", exact: "0.65.0"),
		.package(url: "https://github.com/apple/swift-crypto.git", exact: "5.1.2"),
		.package(url: "https://github.com/apple/swift-collections.git", exact: "1.7.6"),
		.package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
		.package(url: "https://github.com/apple/swift-nio-http2.git", exact: "1.46.1"),
		.package(
			url: "https://github.com/hiimtmac/swift-nio-ssl.git",
			revision: "a2634efc91f6cf18f31a2c1360ed1534a9384994"
		),
	],
	targets: [
		.target(
			name: "Compatibility",
			dependencies: [.product(name: "BasicContainers", package: "swift-collections")],
			swiftSettings: settings
		),
		.target(
			name: "Control",
			dependencies: [
				.target(name: "PlatformFoundation"),
				.target(name: "BART"),
				.target(name: "Keys"),
				.target(name: "Noise"),
				.target(name: "JSONSupport"),
				.target(name: "PacketFilter"),
				.product(name: "Serialization", package: "swift-serialization"),
				.product(name: "SerializationJSON", package: "swift-serialization"),
				.product(name: "NIOCore", package: "swift-nio"),
				.product(name: "Crypto", package: "swift-crypto"),
			],
			swiftSettings: settings
		),
		.target(
			name: "DERP",
			dependencies: [
				.target(name: "Keys"),
				.target(name: "CryptoPrimitives"),
				.target(name: "JSONSupport"),
				.product(name: "Serialization", package: "swift-serialization"),
				.product(name: "SerializationJSON", package: "swift-serialization"),
				.product(name: "NIOCore", package: "swift-nio"),
			],
			swiftSettings: settings
		),
		.target(
			name: "Disco",
			dependencies: [
				.target(name: "Compatibility"), .target(name: "Keys"), .target(name: "BART"),
				.target(name: "CryptoPrimitives"),
			],
			swiftSettings: settings
		),
		.target(
			name: "Dataplane",
			dependencies: [
				.target(name: "Compatibility"),
				.target(name: "BART"),
				.target(name: "Disco"),
				.target(name: "Keys"),
				.target(name: "PacketFilter"),
				.target(name: "RuntimeSupport"),
				.target(name: "Transport"),
				.target(name: "Tunnel"),
				.target(name: "Wire"),
			],
			swiftSettings: settings
		),
		.target(
			name: "Transport",
			dependencies: [
				.target(name: "Compatibility"),
				.target(name: "Tunnel"),
			],
			swiftSettings: settings
		),
		.executableTarget(
			name: "WasmBrowser",
			dependencies: [
				.target(name: "PlatformFoundation"),
				.target(name: "Compatibility"),
				.target(name: "Control"), .target(name: "DERP"), .target(name: "Dataplane"), .target(name: "Transport"),
				.target(name: "Keys"),
				.target(name: "CryptoPrimitives"),
				.target(name: "Noise"),
				.target(name: "JSONSupport"),
				.target(name: "BART"),
				.target(name: "PacketFilter"),
				.target(name: "Tunnel"),
				.target(name: "Netstack"),
				.target(name: "RuntimeSupport"),
				.product(name: "Crypto", package: "swift-crypto"),
				.product(name: "NIOCore", package: "swift-nio"),
				.product(name: "Serialization", package: "swift-serialization"),
				.product(name: "SerializationJSON", package: "swift-serialization"),
				.product(name: "JavaScriptKit", package: "JavaScriptKit"),
				.product(name: "JavaScriptEventLoop", package: "JavaScriptKit"),
				.product(name: "NIOHTTP2", package: "swift-nio-http2"),
				.product(name: "NIOHPACK", package: "swift-nio-http2"),
				.product(name: "NIOSSL", package: "swift-nio-ssl"),
				.product(name: "NIOTLS", package: "swift-nio"),
				.product(name: "NIOHTTP1", package: "swift-nio"),
			],
			exclude: ["JavaScript"],
			swiftSettings: settings + [
				.enableExperimentalFeature("Extern"),
				.define("BROWSER_HTTP2_PROBE"), .define("BROWSER_TLS_PROBE"),
			],
			plugins: [.plugin(name: "BridgeJS", package: "JavaScriptKit")]
		),
		.target(
			name: "Bits",
			dependencies: [.target(name: "Compatibility")],
			swiftSettings: settings
		),
		.target(
			name: "BART",
			dependencies: [.target(name: "Compatibility"), .target(name: "Bits")],
			swiftSettings: settings
		),
		.target(
			name: "PacketFilter",
			dependencies: [
				.target(name: "Compatibility"),
				.target(name: "BART"), .target(name: "Bits"),
				.product(name: "BitCollections", package: "swift-collections"),
			],
			swiftSettings: settings
		),
		.target(name: "RuntimeSupport", dependencies: [.target(name: "Compatibility")], swiftSettings: settings),
		.target(name: "Wire", swiftSettings: settings),
		.target(
			name: "Tunnel",
			dependencies: [
				.target(name: "Compatibility"),
				.target(name: "Keys"), .target(name: "CryptoPrimitives"), .target(name: "Noise"),
				.target(name: "RuntimeSupport"),
			],
			swiftSettings: settings
		),
		.target(
			name: "Netstack",
			dependencies: [
				.target(name: "Compatibility"),
				.target(name: "BART"), .target(name: "Transport"), .target(name: "Tunnel"), .target(name: "Wire"),
				.product(name: "DequeModule", package: "swift-collections"),
			],
			swiftSettings: settings
		),
		.target(name: "PlatformFoundation", swiftSettings: settings),
		.target(
			name: "Keys",
			dependencies: [.target(name: "PlatformFoundation"), .product(name: "Crypto", package: "swift-crypto")],
			swiftSettings: settings
		),
		.target(
			name: "CryptoPrimitives",
			dependencies: [
				.target(name: "PlatformFoundation"), .target(name: "Compatibility"),
				.product(name: "Crypto", package: "swift-crypto"),
			],
			swiftSettings: settings
		),
		.target(
			name: "Noise",
			dependencies: [
				.target(name: "PlatformFoundation"),
				.target(name: "Keys"),
				.target(name: "CryptoPrimitives"),
				.product(name: "Crypto", package: "swift-crypto"),
				.product(name: "NIOCore", package: "swift-nio"),
			],
			swiftSettings: settings
		),
		.target(
			name: "JSONSupport",
			dependencies: [
				.product(name: "Serialization", package: "swift-serialization"),
				.product(name: "SerializationJSON", package: "swift-serialization"),
			],
			swiftSettings: settings
		),
	],
	swiftLanguageModes: [.v6]
)
