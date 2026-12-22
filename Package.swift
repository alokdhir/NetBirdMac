// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NetBirdMac",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/grpc/grpc-swift-2.git", from: "2.0.0"),
        .package(url: "https://github.com/grpc/grpc-swift-protobuf.git", from: "2.0.0"),
        .package(url: "https://github.com/grpc/grpc-swift-nio-transport.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.28.0"),
    ],
    targets: [
        // Generated daemon.proto client (scripts/gen-proto.sh) plus a thin
        // async wrapper around the NetBird daemon socket.
        .target(
            name: "NetBirdCore",
            dependencies: [
                .product(name: "GRPCCore", package: "grpc-swift-2"),
                .product(name: "GRPCProtobuf", package: "grpc-swift-protobuf"),
                .product(name: "GRPCNIOTransportHTTP2", package: "grpc-swift-nio-transport"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "Sources/NetBirdCore",
            exclude: ["Generated/DAEMON_PROTO_VERSION", "Generated/LICENSE-NetBird"]
        ),
        // Smoke-test CLI: prints daemon status over the socket.
        .executableTarget(name: "nbstat", dependencies: ["NetBirdCore"], path: "Sources/nbstat"),
        .testTarget(name: "NetBirdCoreTests", dependencies: ["NetBirdCore"], path: "Tests/NetBirdCoreTests"),
    ]
)
