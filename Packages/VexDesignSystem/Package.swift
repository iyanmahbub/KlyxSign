// swift-tools-version: 5.9
//
//  Package.swift
//  VexDesignSystem
//
//  Pure, stateless SwiftUI design system depending solely on VexShared.
//  Swift's compiler physically forbids importing Engines, Security, Network,
//  or any concrete service/storage adapter.
//

import PackageDescription

let package = Package(
    name: "VexDesignSystem",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "VexDesignSystem",
            targets: ["VexDesignSystem"]
        )
    ],
    dependencies: [
        .package(path: "../VexShared")
    ],
    targets: [
        .target(
            name: "VexDesignSystem",
            dependencies: [
                .product(name: "VexShared", package: "VexShared")
            ]
        )
    ]
)
