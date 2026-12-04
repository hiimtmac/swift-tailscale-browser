// swift-tools-version: 6.4

import PackageDescription

let package = Package(
	name: "WasmNetworking",
	dependencies: [
		.package(url: "https://github.com/swiftwasm/JavaScriptKit.git", exact: "0.63.0")
	],
	targets: [
		.executableTarget(
			name: "WasmNetworking",
			dependencies: [
				.product(name: "JavaScriptKit", package: "JavaScriptKit"),
				.product(name: "JavaScriptEventLoop", package: "JavaScriptKit"),
			],
			exclude: ["JavaScript"],
			swiftSettings: [
				.strictMemorySafety(),
				.enableExperimentalFeature("Lifetimes"),
				.enableExperimentalFeature("Extern"),
				.enableUpcomingFeature("ExistentialAny"),
				.enableUpcomingFeature("InternalImportsByDefault"),
				.enableUpcomingFeature("MemberImportVisibility"),
				.enableUpcomingFeature("ImmutableWeakCaptures"),
				.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
				.enableUpcomingFeature("InferIsolatedConformances"),
			],
			plugins: [.plugin(name: "BridgeJS", package: "JavaScriptKit")]
		)
	],
	swiftLanguageModes: [.v6]
)
