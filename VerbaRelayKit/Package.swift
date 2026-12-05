// swift-tools-version: 6.0
// Platform-neutral logic of the VerbaRelay app: talking to the server, reading the
// streamed transcription events, writing the upload body. Builds and tests on Windows
// and Linux too; no Apple-only frameworks here (the URLSession transport is compiled on
// Apple platforms only).
import PackageDescription

let package = Package(
    name: "VerbaRelayKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "VerbaRelayKit", targets: ["VerbaRelayKit"])],
    targets: [
        .target(name: "VerbaRelayKit"),
        .testTarget(name: "VerbaRelayKitTests", dependencies: ["VerbaRelayKit"]),
    ]
)
