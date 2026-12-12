// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VideoEditor",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "VideoEditor", targets: ["VideoEditor"])],
    dependencies: [
        .package(url: "https://github.com/Phisto/swift-lame.git", exact: "3.100.0"),
    ],
    targets: [
        .target(name: "VideoEditorCore", dependencies: [.product(name: "lame", package: "swift-lame")]),
        .executableTarget(name: "VideoEditor", dependencies: ["VideoEditorCore"]),
        .testTarget(name: "VideoEditorCoreTests", dependencies: ["VideoEditorCore"]),
        .testTarget(name: "VideoEditorTests", dependencies: ["VideoEditor", "VideoEditorCore"]),
    ]
)
