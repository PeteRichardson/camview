// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "camview",
    platforms: [
        // Floor is set by the Protect dependency, which requires macOS 15.
        .macOS(.v15)
    ],
    products: [
        .executable(name: "camview", targets: ["camview"]),
        .executable(name: "StreamdeckLauncher", targets: ["StreamdeckLauncher"]),
        // Consumed by the camgui Xcode project as a local package dependency.
        .library(name: "CamviewCore", targets: ["CamviewCore"]),
    ],
    dependencies: [
        // Pinned to tags rather than `branch: "main"`. Both of these repos have moved
        // ahead of what camview was building via Package.resolved, so a branch pin would
        // silently change behaviour on the next resolve.
        .package(url: "https://github.com/PeteRichardson/Protect", .upToNextMajor(from: "2.0.0")),
        // 3.1.0 is a floor, not a preference: it is the release where `ConfigStorable`
        // gained `Sendable`, which is what lets `configItems` be a file-scope `let` under
        // the Swift 6 language mode below. Anything older and CamviewCore does not compile.
        .package(
            url: "https://github.com/PeteRichardson/SimpleConfig", .upToNextMinor(from: "3.1.0")),
        .package(
            url: "https://github.com/apple/swift-argument-parser.git", .upToNextMajor(from: "1.5.1")
        ),
    ],
    targets: [
        // Shared by the camview CLI and the camgui app. Deliberately free of any
        // ArgumentParser dependency so a GUI with no command line doesn't link it.
        .target(
            name: "CamviewCore",
            dependencies: [
                .product(name: "SimpleConfig", package: "SimpleConfig"),
                // Re-exported (see Protect.swift), not used by this target's own code.
                // Both products need Protect, and camgui reached it by declaring its own
                // copy of the pin in camgui/project.yml — two versions with nothing
                // keeping them in agreement. Routing it through here makes the pin above
                // the only one.
                .product(name: "Protect", package: "Protect"),
            ]
        ),
        .executableTarget(
            name: "camview",
            dependencies: [
                "CamviewCore",
                .product(name: "Protect", package: "Protect"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        // One binary, copied to 15 names by Scripts/build-launchers.sh. It derives its
        // liveview from its own executable name, so there is no per-app source variant.
        .executableTarget(
            name: "StreamdeckLauncher"
        ),
        .testTarget(
            name: "CamviewCoreTests",
            dependencies: ["CamviewCore"]
        ),
        // Depends on the executable target so `@testable import camview` can reach the
        // CLI's own types. SwiftPM links an executable target into a test bundle fine on
        // macOS; `@main` is not an obstacle.
        .testTarget(
            name: "CamviewCLITests",
            dependencies: ["camview"]
        ),
    ]
)
