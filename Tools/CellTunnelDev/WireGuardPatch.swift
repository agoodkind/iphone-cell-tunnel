//
//  WireGuardPatch.swift
//  CellTunnelDev
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-09.
//  Copyright © 2026, all rights reserved.
//

import CellTunnelLog
import CryptoKit
import Foundation

private let patchLogger = CellTunnelLog.logger(category: .build)
private let gitObjectIDLength = 40
private let sha256HexLength = 64
private let patchPathComponentCount = 2

// MARK: - WireGuardPatchManifest

/// Patch catalog describing the upstream WireGuard repository commit and the
/// ordered patch series applied on top of it, mirroring lmd's patch manifest.
struct WireGuardPatchManifest: Decodable {
  let version: Int
  let sources: [Source]

  struct Source: Decodable {
    let name: String
    let upstreamRepository: String
    let upstreamCommit: String
    let expectedTree: String
    let patches: [Patch]

    enum CodingKeys: String, CodingKey {
      case name, patches
      case upstreamRepository = "upstream_repository"
      case upstreamCommit = "upstream_commit"
      case expectedTree = "expected_tree"
    }
  }

  struct Patch: Decodable {
    let path: String
    let sha256: String
    let expectedTree: String

    enum CodingKeys: String, CodingKey {
      case path, sha256
      case expectedTree = "expected_tree"
    }
  }

  func validate() throws {
    guard version == 1 else {
      throw ToolError.failure("WireGuard patch manifest version must be 1, got \(version)")
    }
    guard !sources.isEmpty else {
      throw ToolError.failure("WireGuard patch manifest must list at least one source")
    }
    for source in sources {
      try validateSource(source)
    }
  }

  private func validateSource(_ source: Source) throws {
    guard !source.name.isEmpty, !source.upstreamRepository.isEmpty else {
      throw ToolError.failure("WireGuard patch source requires name and upstream_repository")
    }
    guard Self.isHex(source.upstreamCommit, count: gitObjectIDLength),
      Self.isHex(source.expectedTree, count: gitObjectIDLength)
    else {
      throw ToolError.failure("Invalid git object ID in WireGuard patch source \(source.name)")
    }
    guard !source.patches.isEmpty else {
      throw ToolError.failure("WireGuard patch source \(source.name) requires at least one patch")
    }
    for (offset, patch) in source.patches.enumerated() {
      let prefix = String(format: "%@/%04d-", source.name, offset + 1)
      try validatePatch(patch, prefix: prefix)
    }
    guard source.patches.last?.expectedTree == source.expectedTree else {
      throw ToolError.failure(
        "Final patch tree does not match expected_tree for \(source.name)")
    }
  }

  private func validatePatch(_ patch: Patch, prefix: String) throws {
    let components = patch.path.split(separator: "/")
    guard patch.path.hasPrefix(prefix),
      patch.path.hasSuffix(".patch"),
      components.count == patchPathComponentCount,
      !patch.path.contains("..")
    else {
      throw ToolError.failure("Invalid or out-of-order patch path: \(patch.path)")
    }
    guard Self.isHex(patch.sha256, count: sha256HexLength),
      Self.isHex(patch.expectedTree, count: gitObjectIDLength)
    else {
      throw ToolError.failure("Invalid checksum or tree ID for patch \(patch.path)")
    }
  }

  private static func isHex(_ value: String, count: Int) -> Bool {
    let hexDigits = Set("0123456789abcdef".utf8)
    return value.utf8.count == count && value.utf8.allSatisfy { hexDigits.contains($0) }
  }
}

// MARK: - WireGuardPatch

/// Fetches upstream `WireGuard/wireguard-apple` at the pinned commit, verifies
/// and replays the committed patch series in an isolated git index, and checks
/// out the verified tree into `Tuist/.vendor-src/wireguard-apple`.
enum WireGuardPatch {
  static let patchesDirectory: URL = repoRoot.appendingPathComponent("patches", isDirectory: true)
  static let manifestURL: URL = patchesDirectory.appendingPathComponent("manifest.json")
  static let sourceDirectory: URL =
    repoRoot
    .appendingPathComponent("Tuist", isDirectory: true)
    .appendingPathComponent(".vendor-src", isDirectory: true)
    .appendingPathComponent("wireguard-apple", isDirectory: true)
  static let cacheDirectory: URL =
    repoRoot
    .appendingPathComponent(".build", isDirectory: true)
    .appendingPathComponent("vendor-cache", isDirectory: true)

  private static let stampURL: URL =
    repoRoot
    .appendingPathComponent("Tuist", isDirectory: true)
    .appendingPathComponent(".vendor-src", isDirectory: true)
    .appendingPathComponent("wireguard-apple.stamp")

  /// Top-level directories Tuist and SwiftPM generate inside the local
  /// `wireguard-apple` package directory after patch materialization.
  private static let generatedVendorPaths: [String] = [
    ".build",
    "Derived",
    "WireGuardKit.xcodeproj",
  ]

  static func ensurePrepared() throws {
    patchLogger.notice("verifying wireguard-apple patch manifest")
    let manifestData = try Data(contentsOf: manifestURL)
    let manifest = try JSONDecoder().decode(WireGuardPatchManifest.self, from: manifestData)
    try manifest.validate()
    guard let source = manifest.sources.first(where: { $0.name == "wireguard-apple" }) else {
      throw ToolError.failure("patches/manifest.json does not declare wireguard-apple")
    }
    let expectedStamp = "\(sha256Hex(manifestData)):\(source.expectedTree)"
    if isCurrent(expectedStamp: expectedStamp, expectedTree: source.expectedTree) {
      patchLogger.notice("wireguard-apple patched source is current")
      return
    }
    try apply(
      source: source,
      patchesDirectory: patchesDirectory,
      outputDirectory: sourceDirectory,
      cacheDirectory: cacheDirectory
    )
    try expectedStamp.write(to: stampURL, atomically: true, encoding: .utf8)
  }

  /// Flattens Tuist's nested local-package group for WireGuardKit into a
  /// container-relative Dependencies group so Xcode and swift-mk's dead-code
  /// workspace scanner resolve `WireGuardKit.xcodeproj` consistently.
  static func normalizeWorkspace() throws {
    let workspaceDataURL =
      repoRoot
      .appendingPathComponent("CellTunnel.xcworkspace", isDirectory: true)
      .appendingPathComponent("contents.xcworkspacedata")
    guard fileManager.fileExists(atPath: workspaceDataURL.path) else {
      return
    }
    let content = try String(contentsOf: workspaceDataURL, encoding: .utf8)
    let nestedPattern = """
         <Group
            location = "group:Tuist"
            name = "Tuist">
            <Group
               location = "group:.vendor-src"
               name = ".vendor-src">
               <FileRef
                  location = "group:wireguard-apple/WireGuardKit.xcodeproj">
               </FileRef>
            </Group>
         </Group>
      """
    let flatGroup = """
         <Group
            location = "container:"
            name = "Dependencies">
            <FileRef
               location = "group:Tuist/.vendor-src/wireguard-apple/WireGuardKit.xcodeproj">
            </FileRef>
         </Group>
      """
    guard content.contains(nestedPattern) else {
      patchLogger.notice("workspace file did not contain nested WireGuardKit group")
      return
    }
    let updated = content.replacingOccurrences(of: nestedPattern, with: flatGroup)
    try updated.write(to: workspaceDataURL, atomically: true, encoding: .utf8)
    patchLogger.notice("normalized WireGuardKit reference in CellTunnel.xcworkspace")
  }

  static func apply(
    source: WireGuardPatchManifest.Source,
    patchesDirectory: URL,
    outputDirectory: URL,
    cacheDirectory: URL,
    upstreamURLOverride: String? = nil
  ) throws {
    try verifyPatchChecksums(source: source, patchesDirectory: patchesDirectory)
    let bareCache = try ensureUpstreamCommit(
      source: source,
      cacheDirectory: cacheDirectory,
      upstreamURLOverride: upstreamURLOverride
    )
    try replayAndCheckout(
      source: source,
      bareCache: bareCache,
      patchesDirectory: patchesDirectory,
      outputDirectory: outputDirectory
    )
  }

  private static func isCurrent(expectedStamp: String, expectedTree: String) -> Bool {
    let packageManifest = sourceDirectory.appendingPathComponent("Package.swift")
    guard fileManager.fileExists(atPath: packageManifest.path),
      fileManager.fileExists(atPath: stampURL.path)
    else {
      return false
    }
    do {
      let stored = try String(contentsOf: stampURL, encoding: .utf8)
      guard stored.trimmingCharacters(in: .whitespacesAndNewlines) == expectedStamp else {
        return false
      }
      return try computeDirectoryTree(at: sourceDirectory) == expectedTree
    } catch {
      patchLogger.warning(
        "failed to verify wireguard-apple checkout: \(error.localizedDescription, privacy: .public)"
      )
      return false
    }
  }

  static func computeDirectoryTree(at directory: URL) throws -> String {
    let temporary = fileManager.temporaryDirectory.appendingPathComponent(
      "celltunnel-wg-verify-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: temporary, withIntermediateDirectories: false)
    defer {
      do {
        try fileManager.removeItem(at: temporary)
      } catch {
        patchLogger.warning(
          "failed to remove temporary tree verify directory: \(error.localizedDescription, privacy: .public)"
        )
      }
    }

    let bareRepo = temporary.appendingPathComponent("verify.git", isDirectory: true)
    _ = try git(["init", "--bare", "--quiet", bareRepo.path])
    let prefix = [
      "-C", directory.path,
      "--git-dir", bareRepo.path,
      "--work-tree", directory.path,
    ]
    let environment: [String: String] = [
      "GIT_INDEX_FILE": temporary.appendingPathComponent("index").path,
      "GIT_OBJECT_DIRECTORY": bareRepo.appendingPathComponent("objects").path,
    ]
    let exclusions = generatedVendorPaths.map { ":(exclude,top)\($0)" }
    _ = try git(
      prefix + ["add", "--all", "--force", "--", "."] + exclusions,
      environment: environment
    )
    return try git(["--git-dir", bareRepo.path, "write-tree"], environment: environment)
  }

  private static func verifyPatchChecksums(
    source: WireGuardPatchManifest.Source,
    patchesDirectory: URL
  ) throws {
    for patch in source.patches {
      let patchURL = patchesDirectory.appendingPathComponent(patch.path)
      guard fileManager.fileExists(atPath: patchURL.path) else {
        throw ToolError.failure("Missing WireGuard patch file: \(patchURL.path)")
      }
      let actual = sha256Hex(try Data(contentsOf: patchURL))
      guard actual == patch.sha256 else {
        throw ToolError.failure(
          "Patch checksum mismatch for \(patch.path): got \(actual), want \(patch.sha256)")
      }
    }
  }

  private static func ensureUpstreamCommit(
    source: WireGuardPatchManifest.Source,
    cacheDirectory: URL,
    upstreamURLOverride: String?
  ) throws -> URL {
    let bareCache = cacheDirectory.appendingPathComponent("\(source.name).git", isDirectory: true)
    if !fileManager.fileExists(atPath: bareCache.path) {
      try fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
      _ = try git(["init", "--bare", "--quiet", bareCache.path])
    }
    let commitCheck = try gitResult([
      "-C", bareCache.path, "cat-file", "-e", "\(source.upstreamCommit)^{commit}",
    ])
    if commitCheck.status != 0 {
      printToolOutput("git cat-file exited \(commitCheck.status). \(commitCheck.output)")
      let remoteURL = upstreamURLOverride ?? "https://github.com/\(source.upstreamRepository).git"
      patchLogger.notice(
        "fetching upstream wireguard-apple commit=\(source.upstreamCommit, privacy: .public)"
      )
      _ = try git([
        "-C", bareCache.path, "fetch", "--depth", "1", remoteURL, source.upstreamCommit,
      ])
    }
    let resolved = try git([
      "-C", bareCache.path, "rev-parse", "--verify", "\(source.upstreamCommit)^{commit}",
    ])
    guard resolved == source.upstreamCommit else {
      throw ToolError.failure("Failed to resolve upstream commit \(source.upstreamCommit)")
    }
    return bareCache
  }

  private static func replayAndCheckout(
    source: WireGuardPatchManifest.Source,
    bareCache: URL,
    patchesDirectory: URL,
    outputDirectory: URL
  ) throws {
    patchLogger.notice(
      "replaying wireguard-apple patch series count=\(source.patches.count, privacy: .public)"
    )
    let temporary = fileManager.temporaryDirectory.appendingPathComponent(
      "celltunnel-wg-patch-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: temporary, withIntermediateDirectories: false)
    defer {
      do {
        try fileManager.removeItem(at: temporary)
      } catch {
        patchLogger.warning(
          "failed to remove temporary patch replay directory: \(error.localizedDescription, privacy: .public)"
        )
      }
    }

    let replayBare = temporary.appendingPathComponent("replay.git", isDirectory: true)
    _ = try git(["init", "--bare", "--quiet", replayBare.path])
    let objectDirectory = try git([
      "-C", bareCache.path, "rev-parse", "--path-format=absolute", "--git-path", "objects",
    ])
    let prefix = ["--git-dir", replayBare.path]
    let environment: [String: String] = [
      "GIT_INDEX_FILE": temporary.appendingPathComponent("index").path,
      "GIT_OBJECT_DIRECTORY": replayBare.appendingPathComponent("objects").path,
      "GIT_ALTERNATE_OBJECT_DIRECTORIES": objectDirectory,
    ]

    _ = try git(prefix + ["read-tree", source.upstreamCommit], environment: environment)
    for patch in source.patches {
      let patchPath = patchesDirectory.appendingPathComponent(patch.path).path
      _ = try git(prefix + ["apply", "--cached", "--check", patchPath], environment: environment)
      _ = try git(prefix + ["apply", "--cached", patchPath], environment: environment)
      let tree = try git(prefix + ["write-tree"], environment: environment)
      guard tree == patch.expectedTree else {
        throw ToolError.failure(
          "Replayed tree mismatch after \(patch.path): got \(tree), want \(patch.expectedTree)")
      }
    }

    let finalTree = try git(prefix + ["write-tree"], environment: environment)
    guard finalTree == source.expectedTree else {
      throw ToolError.failure(
        "Final replayed tree mismatch: got \(finalTree), want \(source.expectedTree)")
    }

    let staging = temporary.appendingPathComponent("checkout", isDirectory: true)
    try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
    _ = try git(
      prefix + ["--work-tree", staging.path, "checkout-index", "--all", "--force"],
      environment: environment
    )

    let parent = outputDirectory.deletingLastPathComponent()
    try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
    if fileManager.fileExists(atPath: outputDirectory.path) {
      try fileManager.removeItem(at: outputDirectory)
    }
    try fileManager.moveItem(at: staging, to: outputDirectory)
  }

  private static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { byte in String(format: "%02x", byte) }.joined()
  }

  private static func git(
    _ arguments: [String],
    environment: [String: String] = [:]
  ) throws -> String {
    let result = try gitResult(arguments, environment: environment)
    guard result.status == 0 else {
      throw ToolError.failure(
        "git \(arguments.joined(separator: " ")) failed (\(result.status)): \(result.output)")
    }
    return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func gitResult(
    _ arguments: [String],
    environment: [String: String] = [:]
  ) throws -> CommandResult {
    let subcommand = arguments.first ?? ""
    patchLogger.debug("running git subcommand=\(subcommand, privacy: .public)")
    var overrides = environment
    overrides["GIT_OPTIONAL_LOCKS"] = "0"
    overrides["GIT_CONFIG_NOSYSTEM"] = "1"
    overrides["GIT_CONFIG_GLOBAL"] = "/dev/null"
    overrides["GIT_NO_REPLACE_OBJECTS"] = "1"
    overrides["GIT_TERMINAL_PROMPT"] = "0"
    return try capture(
      "git", arguments, environment: overrides, echoOutput: false, streamErrors: true)
  }
}
