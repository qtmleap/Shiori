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
        .package(url: "https://github.com/kean/Nuke.git", from: "13.0.0"),
        .package(url: "https://github.com/Alamofire/Alamofire.git", from: "5.10.0"),
        // Sign-in and Keychain access shared by the qtmleap Jellyfin apps.
        .package(url: "https://github.com/qtmleap/JellyfinSDK.git", from: "0.2.2"),
    ],
    targets: [
        .target(
            name: "ShioriCore",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "Nuke", package: "Nuke"),
                .product(name: "Alamofire", package: "Alamofire"),
                .product(name: "JellyfinSDK", package: "JellyfinSDK"),
            ],
        ),
        .testTarget(
            name: "ShioriCoreTests",
            dependencies: [
                "ShioriCore",
                .product(name: "Alamofire", package: "Alamofire"),
                .product(name: "JellyfinSDK", package: "JellyfinSDK"),
            ],
        ),
    ],
)
