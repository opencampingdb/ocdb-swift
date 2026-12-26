// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ocdb-swift",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "OpenCampingDBPlaces", targets: ["OpenCampingDBPlaces"]),
        .library(name: "OpenCampingDBFeedback", targets: ["OpenCampingDBFeedback"]),
        // Downloads a release for an app to ship: swift run ocdb-bundle <folder>
        .executable(name: "ocdb-bundle", targets: ["ocdb-bundle"]),
    ],
    targets: [
        .target(
            name: "OpenCampingDBPlaces",
            dependencies: [
                // Apple platforms have both in their SDKs. Linux, which CI also tests on, takes the system's.
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
                .target(name: "CZlib", condition: .when(platforms: [.linux])),
            ]
        ),
        .target(name: "OpenCampingDBFeedback", dependencies: ["OpenCampingDBPlaces"]),
        .executableTarget(name: "ocdb-bundle", dependencies: ["OpenCampingDBPlaces"]),
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .systemLibrary(name: "CZlib", providers: [.apt(["zlib1g-dev"])]),
        .testTarget(
            name: "OpenCampingDBPlacesTests",
            dependencies: [
                "OpenCampingDBPlaces",
                .target(name: "CZlib", condition: .when(platforms: [.linux])),
            ],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "OpenCampingDBFeedbackTests", dependencies: ["OpenCampingDBFeedback"], resources: [.copy("Fixtures")]),
    ]
)
