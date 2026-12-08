// swift-tools-version:5.10
import PackageDescription
import Foundation

let includesExtension = Context.environment["MACEVERYTHING_FREE"] != "1"
    && FileManager.default.fileExists(atPath: Context.packageDirectory + "/Pro/Sources/MacEverythingPro")
var targets: [Target] = [
    .target(name: "CMacEverything", publicHeadersPath: "include"),
    .target(name: "MacEverythingCore", dependencies: ["CMacEverything"]),
    .target(name: "MacEverythingApp", dependencies: ["MacEverythingCore"], resources: [.copy("Resources")]),
    .executableTarget(name: "MacEverything", dependencies: includesExtension ? ["MacEverythingApp", "MacEverythingPro"] : ["MacEverythingApp"],
                      swiftSettings: includesExtension ? [] : [.define("MACEVERYTHING_FREE_BUILD")]),
    .executableTarget(name: "maceverything-cli", dependencies: ["MacEverythingCore"]),
    .executableTarget(name: "maceverything-mcp"),
    .testTarget(name: "MacEverythingCoreTests", dependencies: ["MacEverythingCore", "CMacEverything"]),
    .testTarget(name: "MacEverythingUITests", dependencies: ["MacEverythingApp", "MacEverythingCore"])
]
if includesExtension {
    targets += [
        .target(name: "MacEverythingPro", dependencies: ["MacEverythingApp", "MacEverythingCore"], path: "Pro/Sources/MacEverythingPro",
                resources: [.copy("Resources")]),
        .testTarget(name: "MacEverythingProTests", dependencies: ["MacEverythingPro", "MacEverythingApp"], path: "Pro/Tests/MacEverythingProTests")
    ]
}

let package = Package(
    name: "MacEverything",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MacEverythingCore", targets: ["MacEverythingCore"]), .library(name: "MacEverythingApp", targets: ["MacEverythingApp"]), .executable(name: "maceverything-cli", targets: ["maceverything-cli"]), .executable(name: "maceverything-mcp", targets: ["maceverything-mcp"])],
    targets: targets,
    swiftLanguageVersions: [.v5]
)
