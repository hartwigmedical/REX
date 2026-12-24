// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "REX",
    platforms: [.macOS(.v13)],
    // swift-testing is fetched rather than assumed: it ships with Xcode, and
    // this project has to stay testable with Command Line Tools alone, whose
    // copy SwiftPM does not find. It is held to 6.2: in 0.99.0, #expect passed
    // two Bools compared whatever they were, and 6.3 links a library that
    // SwiftPM finds in Xcode only.
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-testing.git", .upToNextMinor(from: "6.2.4")),
        // Updates for the app, checked only if the person agrees: see Updates.swift.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
        // Observation, which REX's models are built on, for macOS 13, where
        // Apple's arrives only with 14; on 14 and later it hands over to
        // Apple's own. Pinned: 2.0.12 needs a newer Swift than REX builds with.
        .package(url: "https://github.com/pointfreeco/swift-perception", exact: "2.0.11"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.19.0"),
    ],
    targets: [
        .systemLibrary(
            name: "CHTSlib",
            path: "Sources/CHTSlib",
            pkgConfig: "htslib",
            providers: [.brew(["htslib"])]
        ),
        .systemLibrary(
            name: "CDeflate",
            path: "Sources/CDeflate",
            pkgConfig: "libdeflate",
            providers: [.brew(["libdeflate"])]
        ),
        .target(name: "GBCore", dependencies: ["CHTSlib", "CDeflate"],
                // Exclusive access is checked at compile time; checking it
                // again at run time, on every change to a class's fields,
                // cost more than some of the work in the engine's hot loops.
                swiftSettings: [.unsafeFlags(["-enforce-exclusivity=unchecked"])]),
        .executableTarget(name: "rex", dependencies: ["GBCore"]),
        .executableTarget(name: "REXApp", dependencies: ["GBCore", .product(name: "Sparkle", package: "Sparkle"),
                                                    .product(name: "Perception", package: "swift-perception"),
                                                    .product(name: "SwiftTerm", package: "SwiftTerm")]),
        .testTarget(name: "GBCoreTests",
                    dependencies: ["GBCore",
                                   .product(name: "Testing", package: "swift-testing")]),
        .testTarget(name: "REXAppTests",
                    dependencies: ["REXApp",
                                   .product(name: "Testing", package: "swift-testing")]),
    ]
)
