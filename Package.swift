// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SpatialBridge",
    platforms: [.macOS("14.2")],
    products: [.executable(name: "SpatialBridge", targets: ["SpatialBridge"])],
    targets: [
        .target(
            name: "CaptureBridge",
            publicHeadersPath: "include",
            cxxSettings: [.define("DEBUG", .when(configuration: .debug))],
            linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("Foundation")]
        ),
        .executableTarget(
            name: "SpatialBridge",
            dependencies: ["CaptureBridge"],
            swiftSettings: [.unsafeFlags(["-Xcc", "-DDEBUG"], .when(configuration: .debug))],
            linkerSettings: [.linkedFramework("AVFoundation"), .linkedFramework("AppKit"),
                             .linkedFramework("ServiceManagement"), .linkedFramework("WebKit")]
        ),
        .testTarget(name: "SpatialBridgeTests", dependencies: ["SpatialBridge", "CaptureBridge"],
                    swiftSettings: [.unsafeFlags(["-Xcc", "-DDEBUG"], .when(configuration: .debug))])
    ],
    cxxLanguageStandard: .cxx17
)
