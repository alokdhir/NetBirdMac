// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NetBirdMac",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/alokdhir/NWgRPC.git", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.28.0"),
    ],
    targets: [
        // Daemon client: generated daemon.proto messages (Generated/) and
        // typed RPCs (Daemon.swift) over NWgRPC.
        .target(
            name: "NetBirdCore",
            dependencies: [
                .product(name: "NWgRPC", package: "NWgRPC"),
                .product(name: "NWgRPCProtobuf", package: "NWgRPC"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "Sources/NetBirdCore",
            exclude: ["Generated/DAEMON_PROTO_VERSION", "Generated/LICENSE-NetBird", "Generated/daemon.proto"]
        ),
        // The menu bar app.
        .executableTarget(
            name: "NetBirdMac",
            dependencies: ["NetBirdCore"],
            path: "Sources/NetBirdMac",
            exclude: ["Resources", "Assets.xcassets"]  // build.sh copies/compiles them into the bundle
        ),
        // Smoke-test CLI against the live daemon.
        .executableTarget(
            name: "nbstat",
            dependencies: ["NetBirdCore", .product(name: "NWgRPC", package: "NWgRPC"), .product(name: "NWgRPCProtobuf", package: "NWgRPC")],
            path: "Sources/nbstat"
        ),
        .testTarget(name: "NetBirdCoreTests", dependencies: ["NetBirdCore"], path: "Tests/NetBirdCoreTests"),
    ]
)
