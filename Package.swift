// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OpenSurround",
    platforms: [.macOS("14.4")],
    targets: [
        .target(name: "SurroundDSP",
                cSettings: [.unsafeFlags(["-O3"])],
                linkerSettings: [.linkedFramework("AudioToolbox"), .linkedFramework("CoreAudio")]),
        .executableTarget(name: "OpenSurround", dependencies: ["SurroundDSP"]),
    ]
)
