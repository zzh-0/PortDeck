// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "PortDeck",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "PortDeck", targets: ["PortDeck"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-testing.git", exact: "6.2.4")
    ],
    targets: [
        .executableTarget(
            name: "PortDeck",
            path: "Sources/PortDeck",
            exclude: ["Resources"]
        ),
        .testTarget(
            name: "PortDeckTests",
            dependencies: [
                "PortDeck",
                .product(name: "Testing", package: "swift-testing")
            ],
            path: "Tests/PortDeckTests"
        )
    ]
)
