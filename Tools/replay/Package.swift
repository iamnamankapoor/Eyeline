// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "replay", platforms: [.macOS(.v26)],
  dependencies: [.package(path: "../../Packages/EyelineKit")],
  targets: [.executableTarget(name: "replay", dependencies: [.product(name: "TrackingKit", package: "EyelineKit"), .product(name: "ScriptKit", package: "EyelineKit")])])
