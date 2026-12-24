// swift-tools-version: 6.2
import PackageDescription

// swift-testing is fetched rather than assumed: it ships with Xcode, and
// this project has to stay testable with Command Line Tools alone, whose
// copy SwiftPM does not find. It is held to 6.2: in 0.99.0, #expect passed
// two Bools compared whatever they were, and 6.3 links a library that
// SwiftPM finds in Xcode only.
var dependencies: [Package.Dependency] = [
    .package(url: "https://github.com/swiftlang/swift-testing.git", .upToNextMinor(from: "6.2.4")),
]
var coreDependencies: [Target.Dependency] = ["CHTSlib", "CDeflate"]
var targets: [Target] = [
    .systemLibrary(
        name: "CHTSlib",
        path: "Sources/CHTSlib",
        pkgConfig: "htslib",
        providers: [.brew(["htslib"]), .apt(["libhts-dev"])]
    ),
    .systemLibrary(
        name: "CDeflate",
        path: "Sources/CDeflate",
        pkgConfig: "libdeflate",
        providers: [.brew(["libdeflate"]), .apt(["libdeflate-dev"])]
    ),
    .executableTarget(name: "rex", dependencies: ["GBCore"]),
    .testTarget(name: "GBCoreTests",
                dependencies: ["GBCore",
                               .product(name: "Testing", package: "swift-testing")]),
]
#if os(Linux)
// On Linux only the engine is built, for a shared REX Web server, and
// SHA-256 comes from swift-crypto, CryptoKit's API where CryptoKit is not.
dependencies.append(.package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "5.0.0"))
coreDependencies.append(.product(name: "Crypto", package: "swift-crypto"))
#else
dependencies += [
    // Updates for the app, checked only if the person agrees: see Updates.swift.
    .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    // Observation, which REX's models are built on, for macOS 13, where
    // Apple's arrives only with 14; on 14 and later it hands over to
    // Apple's own. Pinned: 2.0.12 needs a newer Swift than REX builds with.
    .package(url: "https://github.com/pointfreeco/swift-perception", exact: "2.0.11"),
    .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.19.0"),
]
targets += [
    .executableTarget(name: "REXWebApp", dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]),
    .executableTarget(name: "REXApp", dependencies: ["GBCore", .product(name: "Sparkle", package: "Sparkle"),
                                                .product(name: "Perception", package: "swift-perception"),
                                                .product(name: "SwiftTerm", package: "SwiftTerm")]),
    .testTarget(name: "REXAppTests",
                dependencies: ["REXApp",
                               .product(name: "Testing", package: "swift-testing")]),
]
#endif
targets.append(.target(name: "GBCore", dependencies: coreDependencies,
                       // Exclusive access is checked at compile time; checking it
                       // again at run time, on every change to a class's fields,
                       // cost more than some of the work in the engine's hot loops.
                       swiftSettings: [.unsafeFlags(["-enforce-exclusivity=unchecked"])]))

let package = Package(
    name: "REX",
    platforms: [.macOS(.v13)],
    dependencies: dependencies,
    targets: targets
)
