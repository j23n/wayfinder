// swift-tools-version: 6.2
import PackageDescription

/// Everything in Wayfinder that isn't a screen, the drawn map or the directions engine. It has no Apple-only
/// frameworks, so it builds and tests on Linux too.
let package = Package(
    name: "WayfinderKit",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "WayfinderKit", targets: ["WayfinderKit"])],
    targets: [
        .target(
            name: "WayfinderKit",
            dependencies: [
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
                "CZlib",
            ],
            resources: [.copy("Resources/kinds.json")]
        ),
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .systemLibrary(name: "CZlib", providers: [.apt(["zlib1g-dev"])]),
        .testTarget(name: "WayfinderKitTests", dependencies: ["WayfinderKit"], resources: [.copy("Answers")]),
    ]
)
