// swift-tools-version: 6.2
import PackageDescription

// Layering (each target may import only the ones to its left):
//   DishCatalogue ← DishEngine ← WSIEData ← WSIEServices ← WSIEDesign ← WSIEFeatures
//
// DishCatalogue, DishEngine, WSIESim, their tests and the three CLIs are
// Foundation-only and also build on Windows (the native toolchain via
// scripts\swiftw.cmd) and Linux (the `linux` CI job). Everything else needs
// Apple SDKs or GRDB, so it is added only when the manifest is evaluated on
// macOS, the host xcodebuild uses for iOS builds.

var products: [Product] = [
    .library(name: "DishCatalogue", targets: ["DishCatalogue"]),
    .library(name: "DishEngine", targets: ["DishEngine"]),
    .executable(name: "catalogue-lint", targets: ["catalogue-lint"]),
    .executable(name: "wsie-sim", targets: ["wsie-sim"]),
    .executable(name: "wsie-safety", targets: ["wsie-safety"]),
]

var dependencies: [Package.Dependency] = []

var targets: [Target] = [
    .target(name: "DishCatalogue", resources: [.copy("Resources/catalogue.json")]),
    .target(name: "DishEngine", dependencies: ["DishCatalogue"]),
    .executableTarget(name: "catalogue-lint", dependencies: ["DishCatalogue"]),
    // The offline evaluation: the oracle, the sim user and the sweeps.
    // Never linked into the app.
    .target(name: "WSIESim", dependencies: ["DishCatalogue", "DishEngine"]),
    .executableTarget(name: "wsie-sim", dependencies: ["DishCatalogue", "DishEngine", "WSIESim"]),
    .executableTarget(name: "wsie-safety", dependencies: ["DishCatalogue", "DishEngine", "WSIESim"]),
    .testTarget(name: "DishCatalogueTests", dependencies: ["DishCatalogue"]),
    .testTarget(name: "DishEngineTests", dependencies: ["DishEngine", "DishCatalogue"]),
    .testTarget(name: "WSIESimTests", dependencies: ["WSIESim", "DishEngine", "DishCatalogue"]),
]

#if os(macOS)
// Pinned exact: the generated xcodeproj resolves dependencies through its own
// gitignored workspace, so this line is the only version lock CI honors.
// Bump deliberately, never by drift.
dependencies.append(
    .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.1")
)

products += [
    .library(name: "WSIEData", targets: ["WSIEData"]),
    .library(name: "WSIEServices", targets: ["WSIEServices"]),
    .library(name: "WSIEDesign", targets: ["WSIEDesign"]),
    .library(name: "WSIEFeatures", targets: ["WSIEFeatures"]),
]

// UI modules run on the main actor unless a declaration says otherwise.
let mainActorByDefault: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

targets += [
    .target(
        name: "WSIEData",
        dependencies: [
            "DishCatalogue",
            "DishEngine",
            .product(name: "GRDB", package: "GRDB.swift"),
        ]
    ),
    .target(
        name: "WSIEServices",
        dependencies: ["DishEngine"]
    ),
    .target(
        name: "WSIEDesign",
        swiftSettings: mainActorByDefault
    ),
    .target(
        name: "WSIEFeatures",
        dependencies: ["DishCatalogue", "DishEngine", "WSIEData", "WSIEServices", "WSIEDesign"],
        swiftSettings: mainActorByDefault
    ),
    // `shipped-migrations` is read from the source tree by MigrationTests.
    .testTarget(name: "WSIEDataTests", dependencies: [
        "WSIEData", "DishEngine", "DishCatalogue", .product(name: "GRDB", package: "GRDB.swift"),
    ], exclude: ["shipped-migrations"]),
    .testTarget(name: "WSIEServicesTests", dependencies: ["WSIEServices"]),
    .testTarget(name: "WSIEDesignTests", dependencies: ["WSIEDesign"]),
    .testTarget(name: "WSIEFeaturesTests", dependencies: ["WSIEFeatures"]),
]
#endif

let package = Package(
    name: "WSIEKit",
    platforms: [
        .iOS(.v26),
    ],
    products: products,
    dependencies: dependencies,
    targets: targets,
    swiftLanguageModes: [.v6]
)
