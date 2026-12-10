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

// Resolve swift-makefile from SWIFT_MK_DEV_DIR when developing the engine locally,
// or from the .make snapshot that bootstrap.mk and swift.mk provision from
// agoodkind/swift-makefile@main so CellTunnelDev always builds against the latest engine.
let swiftMakefilePath: String = {
  let devDir =
    ProcessInfo.processInfo.environment["SWIFT_MK_DEV_DIR"]?
    .trimmingCharacters(in: .whitespaces) ?? ""
  if !devDir.isEmpty {
    return devDir
  }
  return URL(fileURLWithPath: repositoryRootPath)
    .appendingPathComponent(".make")
    .standardizedFileURL
    .path
}()
let swiftMakefileDependency = Package.Dependency.package(path: swiftMakefilePath)
let swiftMakefilePackageIdentity = URL(fileURLWithPath: swiftMakefilePath).lastPathComponent

let swiftMakefileManagedRootPath = URL(fileURLWithPath: repositoryRootPath)
  .appendingPathComponent(".make/dev/iphone-cell-tunnel")
  .standardizedFileURL
  .path
let cellTunnelRootPath: String = {
  var isDirectory = ObjCBool(false)
  let pathExists = FileManager.default.fileExists(
    atPath: swiftMakefileManagedRootPath,
    isDirectory: &isDirectory
  )
  if pathExists, isDirectory.boolValue {
    return swiftMakefileManagedRootPath
  }
  return repositoryRootPath
}()
let cellTunnelDependency = Package.Dependency.package(path: cellTunnelRootPath)
let cellTunnelPackageIdentity = URL(fileURLWithPath: cellTunnelRootPath).lastPathComponent

let package = Package(
  name: "CellTunnelTools",
  platforms: [
    .macOS(.v15)
  ],
  products: [
    .executable(name: "CellTunnelDev", targets: ["CellTunnelDev"])
  ],
  dependencies: [
    // swift-mk creates this symlink to the repo root with the correct basename, so
    // the self-reference resolves from any worktree. Dependabot reads the manifest
    // before bootstrap creates it, so it falls back to the checkout root above.
    cellTunnelDependency,
    swiftMakefileDependency,
    .package(url: "https://github.com/rarestype/swift-ip.git", from: "0.3.10"),
  ],
  targets: [
    .executableTarget(
      name: "CellTunnelDev",
      dependencies: [
        .product(name: "CellTunnelCore", package: cellTunnelPackageIdentity),
        .product(name: "CellTunnelLog", package: cellTunnelPackageIdentity),
        .product(name: "IP", package: "swift-ip"),
        .product(name: "SwiftMkCore", package: swiftMakefilePackageIdentity),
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
