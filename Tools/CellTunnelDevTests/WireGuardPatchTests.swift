//
//  WireGuardPatchTests.swift
//  CellTunnelDevTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-09.
//  Copyright © 2026, all rights reserved.
//

import CryptoKit
import Foundation
import Testing

@testable import CellTunnelDev

// MARK: - WireGuardPatchTests

/// Verifies that the patch catalog validates checksums, replays patches in an
/// isolated git index against a pinned commit, and checks out the verified tree.
@Suite("WireGuard patch replay")
struct WireGuardPatchTests {
  private func makeTemporaryDirectory() throws -> URL {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("celltunnel-wg-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func runGit(_ arguments: [String], in directory: URL) throws -> String {
    let result = try capture(
      "git",
      ["-C", directory.path] + arguments,
      environment: [
        "GIT_AUTHOR_NAME": "Test",
        "GIT_AUTHOR_EMAIL": "test@example.com",
        "GIT_COMMITTER_NAME": "Test",
        "GIT_COMMITTER_EMAIL": "test@example.com",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": "/dev/null",
      ],
      echoOutput: false,
      streamErrors: true
    )
    try #require(result.status == 0, "git exited \(result.status). \(result.output)")
    return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func removeTemporaryDirectory(_ directory: URL) {
    #expect(throws: Never.self, "could not remove \(directory.path)") {
      try FileManager.default.removeItem(at: directory)
    }
  }

  private func writeGeneratedDirectories(in output: URL) throws {
    for generatedDirectory in [".build", "Derived", "WireGuardKit.xcodeproj"] {
      let directoryURL = output.appendingPathComponent(generatedDirectory, isDirectory: true)
      try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
      try "generated\n".write(
        to: directoryURL.appendingPathComponent("artifact.txt"),
        atomically: true,
        encoding: .utf8
      )
    }
  }

  @Test("replays patch series and verifies expected tree")
  func replaysPatchSeriesAndVerifiesTree() throws {
    let root = try makeTemporaryDirectory()
    defer { removeTemporaryDirectory(root) }

    let upstream = root.appendingPathComponent("upstream", isDirectory: true)
    try FileManager.default.createDirectory(at: upstream, withIntermediateDirectories: true)
    _ = try runGit(["init", "-b", "master"], in: upstream)
    try "hello\n".write(
      to: upstream.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    _ = try runGit(["add", "file.txt"], in: upstream)
    _ = try runGit(["commit", "-m", "base"], in: upstream)
    let baseCommit = try runGit(["rev-parse", "HEAD"], in: upstream)

    try "hello\npatched\n".write(
      to: upstream.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    _ = try runGit(["add", "file.txt"], in: upstream)
    _ = try runGit(["commit", "-m", "patch"], in: upstream)
    let expectedTree = try runGit(["rev-parse", "HEAD^{tree}"], in: upstream)
    let diff = try runGit(["diff", baseCommit, "HEAD"], in: upstream) + "\n"

    let patchesDirectory = root.appendingPathComponent("patches", isDirectory: true)
    let seriesDirectory = patchesDirectory.appendingPathComponent(
      "wireguard-apple", isDirectory: true)
    try FileManager.default.createDirectory(at: seriesDirectory, withIntermediateDirectories: true)
    let patchFile = seriesDirectory.appendingPathComponent("0001-test.patch")
    try diff.write(to: patchFile, atomically: true, encoding: .utf8)
    let checksum = SHA256.hash(data: try Data(contentsOf: patchFile))
      .map { byte in String(format: "%02x", byte) }
      .joined()

    let source = WireGuardPatchManifest.Source(
      name: "wireguard-apple",
      upstreamRepository: "WireGuard/wireguard-apple",
      upstreamCommit: baseCommit,
      expectedTree: expectedTree,
      patches: [
        WireGuardPatchManifest.Patch(
          path: "wireguard-apple/0001-test.patch",
          sha256: checksum,
          expectedTree: expectedTree
        )
      ]
    )
    let manifest = WireGuardPatchManifest(version: 1, sources: [source])
    try manifest.validate()

    let output = root.appendingPathComponent("out", isDirectory: true)
    let cache = root.appendingPathComponent("cache", isDirectory: true)
    try WireGuardPatch.apply(
      source: source,
      patchesDirectory: patchesDirectory,
      outputDirectory: output,
      cacheDirectory: cache,
      upstreamURLOverride: upstream.path
    )

    let contents = try String(
      contentsOf: output.appendingPathComponent("file.txt"), encoding: .utf8)
    #expect(contents == "hello\npatched\n")
    #expect(try WireGuardPatch.computeDirectoryTree(at: output) == expectedTree)

    // Tuist and SwiftPM generate these directories inside the local package
    // checkout after materialization; tree verification must ignore them so
    // subsequent prebuild checks do not wipe WireGuardKit.xcodeproj.
    try writeGeneratedDirectories(in: output)
    #expect(try WireGuardPatch.computeDirectoryTree(at: output) == expectedTree)

    // Modifying a verified source file must invalidate the tree hash.
    try "tampered\n".write(
      to: output.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
    #expect(try WireGuardPatch.computeDirectoryTree(at: output) != expectedTree)
  }

  @Test("rejects mismatched patch checksum")
  func rejectsMismatchedChecksum() throws {
    let root = try makeTemporaryDirectory()
    defer { removeTemporaryDirectory(root) }

    let patchesDirectory = root.appendingPathComponent("patches", isDirectory: true)
    let seriesDirectory = patchesDirectory.appendingPathComponent(
      "wireguard-apple", isDirectory: true)
    try FileManager.default.createDirectory(at: seriesDirectory, withIntermediateDirectories: true)
    try "not matching\n".write(
      to: seriesDirectory.appendingPathComponent("0001-bad.patch"),
      atomically: true,
      encoding: .utf8
    )

    let source = WireGuardPatchManifest.Source(
      name: "wireguard-apple",
      upstreamRepository: "WireGuard/wireguard-apple",
      upstreamCommit: String(repeating: "a", count: 40),
      expectedTree: String(repeating: "b", count: 40),
      patches: [
        WireGuardPatchManifest.Patch(
          path: "wireguard-apple/0001-bad.patch",
          sha256: String(repeating: "0", count: 64),
          expectedTree: String(repeating: "b", count: 40)
        )
      ]
    )

    #expect(throws: Error.self) {
      try WireGuardPatch.apply(
        source: source,
        patchesDirectory: patchesDirectory,
        outputDirectory: root.appendingPathComponent("out", isDirectory: true),
        cacheDirectory: root.appendingPathComponent("cache", isDirectory: true)
      )
    }
  }
}
