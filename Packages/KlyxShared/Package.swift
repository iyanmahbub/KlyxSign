// swift-tools-version: 5.9
//
//  Package.swift
//  KlyxShared
//
//  Zero-dependency Foundation-only domain contracts, DTOs, errors, and capability ports.
//  Swift's compiler enforces that nothing here imports SwiftUI, UIKit, Security,
//  Network, CryptoKit, or any vendored engine symbol.
//

import PackageDescription

let package = Package(
    name: "KlyxShared",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "KlyxShared",
            targets: ["KlyxShared"]
        )
    ],
    dependencies: [],
    targets: [
        .target(
            name: "KlyxShared",
            dependencies: []
        )
    ]
)
