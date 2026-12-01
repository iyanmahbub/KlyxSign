// swift-tools-version: 5.9
//
//  Package.swift
//  VexShared
//
//  Zero-dependency Foundation-only domain contracts, DTOs, errors, and capability ports.
//  Swift's compiler enforces that nothing here imports SwiftUI, UIKit, Security,
//  Network, CryptoKit, or any engine symbol.
//

import PackageDescription

let package = Package(
    name: "VexShared",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "VexShared",
            targets: ["VexShared"]
        )
    ],
    dependencies: [],
    targets: [
        .target(
            name: "VexShared",
            dependencies: []
        )
    ]
)
