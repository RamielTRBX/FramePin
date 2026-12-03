// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "DIGINFlowLite",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "DIGINFlowLite", targets: ["DIGINFlowLite"])
    ],
    targets: [
        .executableTarget(
            name: "DIGINFlowLite",
            path: "Sources/DIGINFlowLite",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
