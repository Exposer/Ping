// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Ping",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Ping", targets: ["Ping"])
    ],
    targets: [
        // Non-UI logic, so it can be unit-tested without launching the app.
        // UI files import it only under `#if SWIFT_PACKAGE`; `build_app.sh`
        // compiles every source file together with `swiftc`, where the
        // import is skipped and all files share one module.
        .target(
            name: "PingCore",
            path: "Sources/PingCore"
        ),
        .executableTarget(
            name: "Ping",
            dependencies: ["PingCore"],
            path: "Sources/Ping"
        ),
        .testTarget(
            name: "PingCoreTests",
            dependencies: ["PingCore"],
            path: "Tests/PingCoreTests"
        )
    ]
)
