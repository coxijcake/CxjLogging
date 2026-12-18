// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "CxjLogging",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "CxjLogging", targets: ["CxjLogging"])],
    targets: [
        .target(
            name: "CxjLogging",
            resources: [.process("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(name: "CxjLoggingTests", dependencies: ["CxjLogging"])
    ]
)
