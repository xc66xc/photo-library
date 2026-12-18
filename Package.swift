// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PhotoLibrary",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "PhotoLibrary", targets: ["PhotoLibraryApp"])
    ],
    targets: [
        .target(
            name: "PhotoLibraryCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "PhotoLibraryApp",
            dependencies: ["PhotoLibraryCore"]
        ),
        .executableTarget(
            name: "PhotoLibraryTestRunner",
            dependencies: ["PhotoLibraryCore"],
            path: "Sources/PhotoLibraryTestRunner"
        )
    ],
    swiftLanguageModes: [.v5]
)
