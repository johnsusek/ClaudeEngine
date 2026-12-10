// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "ClaudeEngine",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "ClaudeEngine", targets: ["ClaudeEngine"])
  ],
  dependencies: [
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2"),
    .package(url: "https://github.com/swiftlang/swift-docc-plugin.git", from: "1.5.0")
  ],
  targets: [
    .target(name: "ClaudeEngine", dependencies: [.product(name: "Subprocess", package: "swift-subprocess")]),
    .testTarget(name: "ClaudeEngineTests", dependencies: ["ClaudeEngine"], resources: [.copy("Fixtures")])
  ],
  swiftLanguageModes: [.v6]
)
