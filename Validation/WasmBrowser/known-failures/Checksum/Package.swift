// swift-tools-version: 6.4
import PackageDescription

let settings: [SwiftSetting] = [
	.strictMemorySafety(), .enableExperimentalFeature("Lifetimes"),
	.enableUpcomingFeature("ExistentialAny"),
	.enableUpcomingFeature("InternalImportsByDefault"),
	.enableUpcomingFeature("MemberImportVisibility"),
	.enableUpcomingFeature("ImmutableWeakCaptures"),
	.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
	.enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
	name: "ChecksumProbe",
	targets: [
		.target(name: "Wire", swiftSettings: settings),
		.executableTarget(name: "ChecksumProbe", dependencies: ["Wire"], swiftSettings: settings),
	],
	swiftLanguageModes: [.v6]
)
