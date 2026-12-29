//
//  BuildActions.swift
//  CellTunnelDev
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-05-24.
//  Copyright © 2026, all rights reserved.
//

import CellTunnelLog
import CryptoKit
import Foundation

private let logger = CellTunnelLog.logger(category: .build)

func generateProject() throws {
  // Materialize the verified patched wireguard-apple tree before Tuist reads
  // Tuist/Package.swift or checks the workspace fingerprint.
  try WireGuardPatch.ensurePrepared()
  if try projectGenerationIsCurrent() {
    try WireGuardPatch.normalizeWorkspace()
    return
  }
  try run(swiftMk, ["toolchain", "install"])
  try run(swiftMk, ["toolchain", "generate"])
  try WireGuardPatch.normalizeWorkspace()
  try recordProjectGenerationFingerprint()
}

private let projectGenerationSources: [URL] = [
  repoRoot.appendingPathComponent("Project.swift"),
  repoRoot.appendingPathComponent("Tuist.swift"),
  repoRoot.appendingPathComponent("Tuist/Package.swift"),
  WireGuardPatch.manifestURL,
]

/// Every directory the project manifest picks up by glob.
///
/// The manifest names no individual file, so the generated project's file list comes
/// from whatever these directories hold at generation time. A file arriving with a pull
/// changes that list while leaving every manifest untouched, and the generated project
/// then compiles a file that uses a type without the file that declares it.
private let projectGenerationSourceRoots: [String] = [
  "Apps/PhoneTunnelProvider",
  "Apps/iOS",
  "Apps/macOS/Agent",
  "Apps/macOS/TunnelProvider",
  "Sources/CellTunnelCore",
  "Sources/CellTunnelLog",
  "Sources/CellTunnelRelay",
  "Tests/CellTunnelPhoneUITests",
]

/// Digests which files the generation globs would pick up, ignoring what they contain.
///
/// Paths alone decide the generated project's file list, so editing a file must leave
/// the digest unchanged and skip a regeneration that would produce an identical
/// project. Adding, deleting, or renaming one changes the list and must force it.
/// A root that does not exist contributes nothing rather than failing, so a checkout
/// that omits an optional directory still generates.
func projectGenerationFileSetDigest(roots: [URL]) throws -> String {
  var paths: [String] = []
  for root in roots {
    let enumerator = fileManager.enumerator(
      at: root,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    )
    guard let enumerator else {
      continue
    }
    for case let fileURL as URL in enumerator {
      let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
      guard values.isRegularFile == true else {
        continue
      }
      paths.append(fileURL.standardizedFileURL.path)
    }
  }
  paths.sort()
  let digest = SHA256.hash(data: Data(paths.joined(separator: "\n").utf8))
  return digest.map { byte in String(format: "%02x", byte) }.joined()
}

private let projectGenerationFingerprintURL: URL =
  repoRoot
  .appendingPathComponent(".build", isDirectory: true)
  .appendingPathComponent("CellTunnelDev", isDirectory: true)
  .appendingPathComponent("project-fingerprint.txt", isDirectory: false)

private func projectGenerationIsCurrent() throws -> Bool {
  let workspacePath = repoRoot.appendingPathComponent("CellTunnel.xcworkspace").path
  let wireGuardProjectPath = WireGuardPatch.sourceDirectory
    .appendingPathComponent("WireGuardKit.xcodeproj", isDirectory: true).path
  guard fileManager.fileExists(atPath: workspacePath),
    fileManager.fileExists(atPath: wireGuardProjectPath)
  else {
    return false
  }
  let fingerprint = try projectGenerationSourceFingerprint()
  guard fileManager.fileExists(atPath: projectGenerationFingerprintURL.path) else {
    return false
  }
  let stored = try String(contentsOf: projectGenerationFingerprintURL, encoding: .utf8)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  return stored == fingerprint
}

private func recordProjectGenerationFingerprint() throws {
  let fingerprint = try projectGenerationSourceFingerprint()
  let parent = projectGenerationFingerprintURL.deletingLastPathComponent()
  try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
  try fingerprint.write(
    to: projectGenerationFingerprintURL, atomically: true, encoding: .utf8)
}

/// Manifest variables that change the generated project rather than the build.
///
/// Tuist forwards only `TUIST_*` variables into manifest evaluation. The signing pair
/// selects which profiles each target pins and whether the tunnel is an app extension
/// or a system extension; one job runs both modes, so a fingerprint blind to them lets
/// the release stage reuse the verify stage's project and sign a product against
/// profiles that do not carry its certificate. The version pair lands in every bundle's
/// Info.plist, so a project generated before the release metadata arrived carries the
/// placeholder version instead of the one being published.
private let projectGenerationManifestVariables = [
  "TUIST_DEVELOPER_ID_SIGNING",
  "TUIST_DISTRIBUTION_SIGNING",
  "TUIST_MARKETING_VERSION",
  "TUIST_CURRENT_PROJECT_VERSION",
]

private func projectGenerationSourceFingerprint() throws -> String {
  var parts: [String] = []
  let team = try developmentTeamFromEnvironment().trimmingCharacters(in: .whitespaces)
  parts.append("team:\(team)")
  let environment = ProcessInfo.processInfo.environment
  for variable in projectGenerationManifestVariables {
    let value = environment[variable] ?? ""
    parts.append("\(variable):\(value)")
  }
  for source in projectGenerationSources {
    let attributes = try fileManager.attributesOfItem(atPath: source.path)
    let modificationDate = attributes[.modificationDate] as? Date ?? Date.distantPast
    let size = attributes[.size] as? Int ?? 0
    let fingerprint = "\(modificationDate.timeIntervalSince1970):\(size)"
    parts.append("\(source.lastPathComponent):\(fingerprint)")
  }
  let roots = projectGenerationSourceRoots.map { root in
    repoRoot.appendingPathComponent(root)
  }
  let fileSet = try projectGenerationFileSetDigest(roots: roots)
  parts.append("files:\(fileSet)")
  return parts.joined(separator: "|")
}

// MARK: - Compilation

func buildSwiftProduct(_ productName: String) throws {
  try run(swiftMk, ["toolchain", "swiftpm", "build", "--product", productName])
}

func installSwiftExecutable(productName: String, outputName: String) throws {
  let result = try capture(
    swiftMk, ["toolchain", "swiftpm", "bin-path"], echoOutput: false, streamErrors: true)
  let binPath = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
  guard result.status == 0, !binPath.isEmpty else {
    throw ToolError.failure("swiftpm bin-path exited \(result.status). \(result.output)")
  }
  let source = URL(fileURLWithPath: binPath).appendingPathComponent(productName)
  let destination = productsDirectory.appendingPathComponent(outputName)
  guard fileManager.fileExists(atPath: source.path) else {
    throw ToolError.failure("built Swift executable not found: \(source.path)")
  }

  try copyReplacingItem(at: source, to: destination)
  try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
}

func buildScheme(
  scheme: String,
  configuration: String,
  destination: String,
  platformName: String,
  action: String = "build",
  provision: Bool = false
) throws {
  logger.notice(
    """
    toolchain scheme=\(scheme, privacy: .public) action=\(action, privacy: .public) \
    configuration=\(configuration, privacy: .public) platform=\(platformName, privacy: .public)
    """
  )
  let configurationBuildDirectory = xcodeConfigurationBuildDirectory(
    configuration: configuration,
    platformName: platformName
  )
  try fileManager.createDirectory(
    at: configurationBuildDirectory, withIntermediateDirectories: true)
  var arguments = [
    "toolchain", action, "--workspace", "CellTunnel.xcworkspace",
    "--scheme", scheme, "--configuration", configuration, "--destination", destination,
    "--derived-data-path", derivedDataDirectory.path,
    "SYMROOT=\(productsDirectory.path)",
    "OBJROOT=\(buildDirectory.appendingPathComponent("Intermediates.noindex").path)",
  ]
  let environment = ProcessInfo.processInfo.environment
  if provision, environment["TUIST_DEVELOPER_ID_SIGNING"] != "1",
    environment["TUIST_DISTRIBUTION_SIGNING"] != "1"
  {
    arguments.append("--allow-provisioning-updates")
    try run(swiftMk, arguments, environment: provisioningEnvironment())
  } else {
    try run(swiftMk, arguments)
  }
}

func buildPhoneDevice(configuration: String) throws {
  try buildScheme(
    scheme: "CellTunnelPhone",
    configuration: configuration,
    destination: ProcessInfo.processInfo.environment["IOS_DEVICE_DESTINATION"]
      ?? "generic/platform=iOS",
    platformName: iOSDevicePlatformName,
    provision: true
  )
}

func installBuiltPhoneDevice(configuration: String) throws {
  let deviceIdentifier = try selectedPhoneDeviceIdentifier()
  let appPath = phoneDeviceAppPath(configuration: configuration)
  guard fileManager.fileExists(atPath: appPath.path) else {
    throw ToolError.failure("built phone app not found: \(appPath.path)")
  }
  try run(
    "xcrun",
    [
      "devicectl",
      "device",
      "install",
      "app",
      "--device",
      deviceIdentifier,
      appPath.path,
    ]
  )
}

func launchPhoneDevice() throws {
  try launchInstalledPhoneDevice()
}

// MARK: - WireGuard Go bridge

/// The patched wireguard-apple Go bridge sources materialized from upstream.
private let wireGuardGoBridgeSourcePath: URL =
  WireGuardPatch.sourceDirectory
  .appendingPathComponent("Sources", isDirectory: true)
  .appendingPathComponent("WireGuardKitGo", isDirectory: true)

/// Where `libwg-go.a` lands so WireGuardKit's `LIBRARY_SEARCH_PATHS` finds it.
private let wireGuardGoBridgeLibraryDirectory: URL =
  repoRoot
  .appendingPathComponent(".build", isDirectory: true)
  .appendingPathComponent("vendor", isDirectory: true)

/// Scratch directory for the bridge build.
private let wireGuardGoBridgeTempDirectory: URL =
  repoRoot
  .appendingPathComponent(".build", isDirectory: true)
  .appendingPathComponent("vendor-temp", isDirectory: true)

/// Builds the WireGuard Go bridge static library before xcodebuild runs. The
/// library is consumed by WireGuardKit's `WireGuardKitGo` target, an external
/// Tuist-generated target with no dependencies that links `-lwg-go` and so
/// builds first in the graph. No xcodebuild build phase can produce the library
/// in time, so it is built here, at the start of every build, before the
/// xcodebuild graph starts.
func buildWireGuardGoBridge() throws {
  try WireGuardPatch.ensurePrepared()
  guard fileManager.fileExists(atPath: wireGuardGoBridgeSourcePath.path) else {
    throw ToolError.failure(
      """
      wireguard-apple WireGuardKitGo source not found at \
      \(wireGuardGoBridgeSourcePath.path); patch preparation did not materialize Sources/WireGuardKitGo
      """
    )
  }
  try fileManager.createDirectory(
    at: wireGuardGoBridgeLibraryDirectory, withIntermediateDirectories: true)
  try fileManager.createDirectory(
    at: wireGuardGoBridgeTempDirectory, withIntermediateDirectories: true)
  try run(
    "make",
    [
      "-C", wireGuardGoBridgeSourcePath.path,
      "build",
    ],
    environment: [
      "CONFIGURATION_BUILD_DIR": wireGuardGoBridgeLibraryDirectory.path,
      "CONFIGURATION_TEMP_DIR": wireGuardGoBridgeTempDirectory.path,
      "ARCHS": "arm64",
      "PLATFORM_NAME": "macosx",
    ]
  )
}

func selectedPhoneDeviceIdentifier() throws -> String {
  let environment = ProcessInfo.processInfo.environment
  for key in ["CELL_TUNNEL_IOS_DEVICE_ID", "IOS_DEVICE_ID", "IOS_DEVICE_UDID"] {
    if let value = environment[key], !value.isEmpty {
      return value
    }
  }

  let result = try capture("xcrun", ["xcdevice", "list"], echoOutput: false)
  guard result.status == 0 else {
    throw ToolError.failure("xcrun xcdevice list failed")
  }
  let devices = try JSONDecoder().decode([XcodeDevice].self, from: Data(result.output.utf8))
  let availablePhones = devices.filter { device in
    !device.simulator && device.available && device.platform == "com.apple.platform.iphoneos"
  }
  guard availablePhones.count == 1, let phone = availablePhones.first else {
    let names = availablePhones.map { "\($0.name) (\($0.identifier))" }.joined(separator: ", ")
    throw ToolError.failure(
      "expected one available iPhone device, found \(availablePhones.count): \(names)")
  }
  return phone.identifier
}

// MARK: - Checks

func testProject() throws {
  try run(swiftMk, ["toolchain", "swiftpm", "test"])
  try run(swiftMk, ["toolchain", "swiftpm", "test", "--package-path", "Tools"])
}

func analyzeProject() throws {
  try requireTool("swiftlint")
  try requireTool("periphery")
  try generateProject()
  try xcodeAnalyze()
  try swiftLintAnalyze()
  try run("periphery", ["scan", "--config", ".make/periphery.yml"])
}

func xcodeAnalyze() throws {
  try buildScheme(
    scheme: "CellTunnelAgent",
    configuration: "Debug",
    destination: "platform=macOS",
    platformName: macOSPlatformName,
    action: "analyze"
  )
  try buildScheme(
    scheme: "CellTunnelTunnelProvider",
    configuration: "Debug",
    destination: "platform=macOS",
    platformName: macOSPlatformName,
    action: "analyze"
  )
  try buildScheme(
    scheme: "CellTunnelPhone",
    configuration: "Debug",
    destination: ProcessInfo.processInfo.environment["IOS_SIMULATOR_DESTINATION"]
      ?? "generic/platform=iOS Simulator",
    platformName: iOSSimulatorPlatformName,
    action: "analyze"
  )
}

func swiftLintAnalyze() throws {
  logger.notice("swiftlint analyze compiler-log build starting")
  let analyzeDirectory = buildDirectory.appendingPathComponent("Analyze")
  try fileManager.createDirectory(at: analyzeDirectory, withIntermediateDirectories: true)
  let compilerLog = analyzeDirectory.appendingPathComponent("swiftlint-xcodebuild.log")
  try run(
    swiftMk,
    [
      "toolchain", "build", "--scheme", "CellTunnelAgent", "--workspace", "CellTunnel.xcworkspace",
      "--destination", "platform=macOS", "--clean", "--log-path", compilerLog.path,
      "--derived-data-path", analyzeDirectory.appendingPathComponent("SwiftLintDerivedData").path,
      "COMPILATION_CACHE_ENABLE_CACHING=NO",
    ]
  )
  try run(
    "swiftlint",
    [
      "analyze",
      "--strict",
      "--config",
      ".make/swiftlint.yml",
      "--compiler-log-path",
      compilerLog.path,
    ]
  )
}

func cleanProject() throws {
  logger.notice("cleaning build and product outputs")
  let paths = [
    buildDirectory,
    productsDirectory,
    repoRoot.appendingPathComponent(".build"),
    repoRoot.appendingPathComponent("Tools/.build"),
    repoRoot.appendingPathComponent("CellTunnel.xcodeproj"),
    repoRoot.appendingPathComponent("CellTunnel.xcworkspace"),
  ]

  for path in paths where fileManager.fileExists(atPath: path.path) {
    try fileManager.removeItem(at: path)
  }
}
