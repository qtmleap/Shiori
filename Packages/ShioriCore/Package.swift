// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShioriCore",
    defaultLocalization: "ja",
    platforms: [
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "ShioriCore",
            targets: ["ShioriCore"],
        ),
    ],
    dependencies: [
        // All dependencies are strictly MIT-licensed
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.7.0"),
        .package(url: "https://github.com/kishikawakatsumi/KeychainAccess.git", from: "4.2.2"),
        .package(url: "https://github.com/kean/Nuke.git", from: "13.0.0"),
        .package(url: "https://github.com/kean/Get.git", from: "2.2.0"),
    ],
    targets: [
        .target(
            name: "ShioriCore",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "KeychainAccess", package: "KeychainAccess"),
                .product(name: "Nuke", package: "Nuke"),
                .product(name: "Get", package: "Get"),
            ],
        ),
        .testTarget(
            name: "ShioriCoreTests",
            dependencies: ["ShioriCore"],
        ),
    ],
)
