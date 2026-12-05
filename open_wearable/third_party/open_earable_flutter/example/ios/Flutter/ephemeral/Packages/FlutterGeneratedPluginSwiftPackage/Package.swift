// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.
//
// Generated file. Do not edit.
//

import PackageDescription

let package = Package(
    name: "FlutterGeneratedPluginSwiftPackage",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "FlutterGeneratedPluginSwiftPackage", type: .static, targets: ["FlutterGeneratedPluginSwiftPackage"])
    ],
    dependencies: [
        .package(name: "file_picker", path: "../.packages/file_picker-11.0.3"),
        .package(name: "flutter_archive", path: "../.packages/flutter_archive-6.3.2"),
        .package(name: "permission_handler_apple", path: "../.packages/permission_handler_apple-9.6.5"),
        .package(name: "universal_ble", path: "../.packages/universal_ble-2.3.0"),
        .package(name: "FlutterFramework", path: "../.packages/FlutterFramework")
    ],
    targets: [
        .target(
            name: "FlutterGeneratedPluginSwiftPackage",
            dependencies: [
                .product(name: "file-picker", package: "file_picker"),
                .product(name: "flutter-archive", package: "flutter_archive"),
                .product(name: "permission-handler-apple", package: "permission_handler_apple"),
                .product(name: "universal-ble", package: "universal_ble"),
                .product(name: "FlutterFramework", package: "FlutterFramework")
            ]
        )
    ]
)
