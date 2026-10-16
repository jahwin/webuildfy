// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WebuildfyMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Webuildfy", targets: ["WebuildfyMac"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.10.0"),
    ],
    targets: [
        .executableTarget(
            name: "WebuildfyMac",
            dependencies: ["SwiftTerm"],
            path: "Sources",
            resources: [
                .process("Resources"),
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(name: "WebuildfyMacTests", dependencies: ["WebuildfyMac"], path: "Tests"),
    ]
)
