// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Baby",
  platforms: [.macOS(.v14)],
  targets: [
    .target(name: "BabyUpdate"),
    .target(name: "BabyControl"),
    .target(name: "BabyIntegrations"),
    .executableTarget(
      name: "Baby", dependencies: ["BabyUpdate", "BabyControl", "BabyIntegrations"]),
    .executableTarget(name: "BabyCLI", dependencies: ["BabyControl", "BabyIntegrations"]),
    .executableTarget(name: "baby-update-tool", dependencies: ["BabyUpdate"]),
    .testTarget(name: "BabyTests", dependencies: ["Baby", "BabyIntegrations"]),
    .testTarget(name: "BabyControlTests", dependencies: ["BabyControl"]),
    .testTarget(name: "BabyCLITests", dependencies: ["BabyCLI", "BabyIntegrations"]),
    .testTarget(name: "BabyIntegrationsTests", dependencies: ["BabyIntegrations"]),
    .testTarget(name: "BabyUpdateTests", dependencies: ["BabyUpdate", "baby-update-tool"]),
  ]
)
