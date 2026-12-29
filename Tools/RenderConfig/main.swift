//
//  main.swift
//  CellTunnelDev
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-27.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import OSLog

let logger = Logger(subsystem: "io.goodkind.celltunnel", category: "build")

// MARK: - Build identity

func git(_ arguments: [String]) throws -> String {
  logger.debug("Reading the Git build identity")
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["git"] + arguments
  let output = Pipe()
  process.standardOutput = output
  try process.run()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines) else {
    FileHandle.standardError.write(Data("Git returned invalid UTF-8.\n".utf8))
    exit(1)
  }
  guard process.terminationStatus == 0 else {
    FileHandle.standardError.write(
      Data("git \(arguments) exited \(process.terminationStatus)\n\(value)\n".utf8))
    exit(process.terminationStatus)
  }
  return value
}

// MARK: - Templates

func render(_ path: String, into output: String, values: [String: String]) throws {
  logger.debug("Rendering \(path)")
  var text = try String(contentsOfFile: path, encoding: .utf8)
  for match in text.matches(of: #/\[\[([A-Z_]+)\]\]/#) {
    let key = String(match.1)
    guard let value = values[key], !value.isEmpty || key == "RELEASE_TAG" else {
      FileHandle.standardError.write(Data("Missing \(key) for \(path). Run make generate.\n".utf8))
      exit(1)
    }
    let replacement =
      output.hasSuffix(".swift") ? String(value.debugDescription.dropFirst().dropLast()) : value
    text = text.replacingOccurrences(of: String(match.0), with: replacement)
  }
  let file = URL(fileURLWithPath: output)
  let data = Data(text.utf8)
  if FileManager.default.contents(atPath: file.path) != data {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: file, options: .atomic)
  }
}

do {
  var values = ProcessInfo.processInfo.environment
  values["GIT_COMMIT"] = try git(["rev-parse", "--short", "HEAD"])
  values["GIT_VERSION"] = try git(["describe", "--tags", "--always", "--dirty"])
  values["GIT_DIRTY"] = String(try !git(["diff", "--name-only"]).isEmpty)
  values["GIT_BRANCH"] = try git(["rev-parse", "--abbrev-ref", "HEAD"])
  try render(
    "Templates/Swift/Config.generated.swift.template",
    into: "Sources/CellTunnelCore/Generated/Config.generated.swift",
    values: values)
  try render(
    "Templates/Plists/agent-launchd.plist.template",
    into: "Generated/CellTunnelAgent/agent-launchd.plist",
    values: values)
} catch {
  FileHandle.standardError.write(
    Data("Failed to render Cell Tunnel configuration. \(error)\n".utf8))
  exit(1)
}
