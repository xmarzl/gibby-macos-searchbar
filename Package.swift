// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "gibby",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GibbyCore", targets: ["GibbyCore"]),
        .executable(name: "Gibby", targets: ["Gibby"]),
        .executable(name: "gibby-selftest", targets: ["gibby-selftest"]),
        .executable(name: "gibby-bench", targets: ["gibby-bench"]),
    ],
    targets: [
        .target(name: "GibbyCore", path: "Sources/GibbyCore"),
        .executableTarget(
            name: "Gibby",
            dependencies: ["GibbyCore"],
            path: "Sources/Gibby",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Carbon"), .linkedFramework("Contacts")]
        ),
        .executableTarget(name: "gibby-selftest", dependencies: ["GibbyCore"], path: "Sources/gibby-selftest"),
        .executableTarget(name: "gibby-bench", dependencies: ["GibbyCore"], path: "Sources/gibby-bench"),
    ],
    swiftLanguageModes: [.v6]
)
