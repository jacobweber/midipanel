// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MidiPanel",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "MidiPanel", targets: ["MidiPanel"])],
    targets: [
        .executableTarget(
            name: "MidiPanel",
            path: "Sources/MidiPanel",
            resources: [.process("Resources")]
        ),
        .testTarget(name: "MidiPanelTests", dependencies: ["MidiPanel"], path: "Tests/MidiPanelTests"),
    ]
)
