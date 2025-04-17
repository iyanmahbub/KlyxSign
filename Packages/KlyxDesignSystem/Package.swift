// swift-tools-version: 5.9
//
//  Package.swift
//  KlyxDesignSystem
//
//  Pure, stateless SwiftUI design system depending solely on KlyxShared.
//  Swift's compiler physically forbids importing Engines, Security, Network,
//  or any concrete service/storage adapter.
//

import PackageDescription

let package = Package(
    name: "KlyxDesignSystem",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "KlyxDesignSystem",
            targets: ["KlyxDesignSystem"]
        )
    ],
    dependencies: [
        .package(path: "../KlyxShared")
    ],
    targets: [
        .target(
            name: "KlyxDesignSystem",
            dependencies: [
                .product(name: "KlyxShared", package: "KlyxShared")
            ]
        )
    ]
)
