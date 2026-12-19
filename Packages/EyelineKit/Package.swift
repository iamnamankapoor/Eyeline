// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EyelineKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TrackingKit", targets: ["TrackingKit"]),
        .library(name: "ScriptKit", targets: ["ScriptKit"]),
        .library(name: "ConnectKit", targets: ["ConnectKit"]),
    ],
    targets: [
        .target(name: "TrackingKit"),
        .target(name: "ScriptKit"),
        /// The ways in from outside the app, without sockets: the MCP server for AI tools, HTTP and WebSocket
        /// framing, and the checks that keep web pages and other devices out.
        .target(name: "ConnectKit", dependencies: ["ScriptKit"]),
        .testTarget(name: "TrackingKitTests", dependencies: ["TrackingKit"]),
        .testTarget(name: "ScriptKitTests", dependencies: ["ScriptKit"]),
        .testTarget(name: "ConnectKitTests", dependencies: ["ConnectKit", "ScriptKit"]),
    ]
)
