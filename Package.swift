// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "ClaudeEngine",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "ClaudeEngine", targets: ["ClaudeEngine"]),
    .library(name: "ClaudeWorkspace", targets: ["ClaudeWorkspace"])
  ],
  dependencies: [
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2")
  ],
  targets: [
    .target(name: "ClaudeEngine", dependencies: [.product(name: "Subprocess", package: "swift-subprocess")]),
    .target(name: "ClaudeWorkspace", dependencies: ["ClaudeEngine"]),
    .testTarget(name: "ClaudeEngineTests", dependencies: ["ClaudeEngine"], resources: [.copy("Fixtures")]),
    .testTarget(name: "ClaudeWorkspaceTests", dependencies: ["ClaudeWorkspace"])
  ],
  swiftLanguageModes: [.v6]
)
