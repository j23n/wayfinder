// swift-tools-version: 6.2
import PackageDescription

/// Everything in Wayfinder that isn't a screen, the drawn map or the directions engine. It has no Apple-only
/// frameworks, so it builds and tests on Linux too.
let package = Package(
    name: "WayfinderKit",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "WayfinderKit", targets: ["WayfinderKit"]), .executable(name: "packcheck", targets: ["PackCheck"])],
    targets: [
        .target(
            name: "WayfinderKit",
            dependencies: [
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
                "CWayfinderZlib",
                "CNigiri",
                .target(name: "COpeningHours", condition: .when(platforms: [.iOS, .macOS])),
                .target(name: "COpeningHoursLinux", condition: .when(platforms: [.linux])),
            ],
            resources: [.copy("Resources/kinds.json"), .copy("Resources/types.json"), .copy("Resources/towns.sqlite")]
        ),
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .systemLibrary(name: "CWayfinderZlib", providers: [.apt(["zlib1g-dev"])]),
        // Opens a map as the app does, for pipeline/check.py.
        .executableTarget(name: "PackCheck", dependencies: ["WayfinderKit"]),
        // The search in timetables, nigiri. Sources/CNigiri/update.sh copies it.
        .target(
            name: "CNigiri",
            exclude: ["update.sh", "VERSION"],
            cxxSettings: [
                // The search is slow without it, also in a debug build.
                .unsafeFlags(["-O2"]), .define("NDEBUG"),
                .define("FMT_HEADER_ONLY", to: "1"), .define("CISTA_FMT"), .define("CISTA_FNV1A", to: "1"), .define("USE_OS_TZDB", to: "0"),
                .define("OPENTELEMETRY_ABI_VERSION_NO", to: "1"), .define("OPENTELEMETRY_STL_VERSION", to: "2020"),
                .headerSearchPath("shim"), .headerSearchPath("nigiri/include"),
                .disableWarning("shorten-64-to-32"), .disableWarning("deprecated-literal-operator"),
            ] + ["ctx", "utl", "geo", "cista", "fmt", "date", "unordered_dense", "opentelemetry-cpp/api"].map { .headerSearchPath("nigiri/deps/\($0)/include") }
        ),
        // Opening hours, opening-hours-rs. OpeningHours/build.sh makes them.
        .binaryTarget(name: "COpeningHours", path: "Binaries/COpeningHours.xcframework"),
        .binaryTarget(name: "COpeningHoursLinux", path: "Binaries/COpeningHoursLinux.artifactbundle"),
        .testTarget(name: "WayfinderKitTests", dependencies: ["WayfinderKit"], resources: [.copy("Answers")]),
    ],
    cxxLanguageStandard: .cxx2b
)
