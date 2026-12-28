// swift-tools-version: 6.0
//
//  Package.swift
//  CellTunnelDev
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-05-24.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import PackageDescription

let repositoryRootPath = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .standardizedFileURL
  .path

let cellTunnelPackageIdentity = URL(fileURLWithPath: repositoryRootPath).lastPathComponent

let package = Package(
  name: "CellTunnelTools",
  platforms: [
    .macOS(.v15)
  ],
  products: [
    .executable(name: "CellTunnelDev", targets: ["CellTunnelDev"])
  ],
  dependencies: [
    .package(path: repositoryRootPath),
    .package(url: "https://github.com/rarestype/swift-ip.git", from: "0.3.10"),
  ],
  targets: [
    .executableTarget(name: "RenderConfig", path: "RenderConfig"),
    .executableTarget(
      name: "CellTunnelDev",
      dependencies: [
        .product(name: "CellTunnelCore", package: cellTunnelPackageIdentity),
        .product(name: "CellTunnelLog", package: cellTunnelPackageIdentity),
        .product(name: "IP", package: "swift-ip"),
      ],
      path: "CellTunnelDev"
    ),
    .testTarget(
      name: "CellTunnelDevTests",
      dependencies: ["CellTunnelDev"],
      path: "CellTunnelDevTests"
    ),
  ]
)
