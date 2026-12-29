//
//  BuildDispatch.swift
//  CellTunnelDev
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-05-24.
//  Copyright © 2026, all rights reserved.
//

import CellTunnelCore
import CellTunnelLog
import Foundation

enum BuildDispatch {}

private let buildDispatchLogger = CellTunnelLog.logger(category: .build)

// MARK: - BuildTarget

enum BuildTarget: String, CaseIterable {
  case all
  case daemon
  case iphoneDevice = "iphone-device"
  case iphoneSimulator = "iphone-simulator"
  case mac
  case macCatalyst = "mac-catalyst"
}

let buildTargetUsage = BuildTarget.allCases.map(\.rawValue).joined(separator: "|")

// Guest validation and reinstalls use the public Make targets.
func buildProjects(targets: [BuildTarget], configuration: String) throws {
  let names = targets.map { target in
    switch target {
    case .iphoneDevice: return "build-iphone"
    case .iphoneSimulator: return "build-iphone-sim"
    case .macCatalyst: return "build-catalyst"
    default: return "build-\(target.rawValue)"
    }
  }
  try run("make", names + ["CONFIG=\(configuration)"])
}

/// Compile one target without lint. `swift-mk build` runs lint before this command, and
/// release runners do not install the lint tools.
func compileProject(target: BuildTarget, configuration: String) throws {
  try runBuildPrologue()
  try buildCLI()
  try buildTargets(target: target, configuration: configuration)
  try printBuildArtifactFingerprints(target: target, configuration: configuration)
}

// MARK: - Platform builds

private func buildTargets(target: BuildTarget, configuration: String) throws {
  switch target {
  case .daemon:
    try buildMacAgent(configuration: configuration)
  case .mac:
    try buildMacAgent(configuration: configuration)
    try buildMacTunnelProvider(configuration: configuration)
  case .macCatalyst:
    try buildMacCatalyst(configuration: configuration)
  case .iphoneSimulator:
    try buildIPhoneSimulator(configuration: configuration)
  case .iphoneDevice:
    try buildPhoneDevice(configuration: configuration)
  case .all:
    try buildMacAgent(configuration: configuration)
    try buildMacTunnelProvider(configuration: configuration)
    try buildMacCatalyst(configuration: configuration)
    try buildIPhoneSimulator(configuration: configuration)
    try buildPhoneDevice(configuration: configuration)
  }
}

private func runBuildPrologue() throws {
  buildDispatchLogger.notice("build prologue starting generate, wireguard go bridge")
  try generateProject()
  // WireGuardKit's WireGuardKitGo target links this library during xcodebuild.
  try buildWireGuardGoBridge()
}

private func buildCLI() throws {
  try buildSwiftProduct("celltunnelctl")
  try fileManager.createDirectory(at: productsDirectory, withIntermediateDirectories: true)
  try installSwiftExecutable(productName: "celltunnelctl", outputName: "celltunnelctl")
}

private func buildMacAgent(configuration: String) throws {
  buildDispatchLogger.notice(
    "building CellTunnelAgent scheme configuration=\(configuration, privacy: .public)"
  )
  try buildScheme(
    scheme: "CellTunnelAgent",
    configuration: configuration,
    destination: "platform=macOS",
    platformName: macOSPlatformName,
    provision: true
  )
}

private func buildMacTunnelProvider(configuration: String) throws {
  buildDispatchLogger.notice(
    "building CellTunnelTunnelProvider scheme configuration=\(configuration, privacy: .public)"
  )
  try buildScheme(
    scheme: "CellTunnelTunnelProvider",
    configuration: configuration,
    destination: "platform=macOS",
    platformName: macOSPlatformName,
    provision: true
  )
}

private func buildIPhoneSimulator(configuration: String) throws {
  try buildScheme(
    scheme: "CellTunnelPhone",
    configuration: configuration,
    destination: ProcessInfo.processInfo.environment["IOS_SIMULATOR_DESTINATION"]
      ?? "generic/platform=iOS Simulator",
    platformName: iOSSimulatorPlatformName
  )
}

// Builds the iPhone app target as a Mac Catalyst product. The same
// CellTunnelPhone scheme yields the iPhone app and the Mac app; the destination
// variant selects the Mac Catalyst slice, and the Mac build reads the agent over
// XPC rather than hosting a tunnel. The Catalyst entitlements require a
// development certificate, so signing is supplied the way the iPhone device build
// supplies it.
private func buildMacCatalyst(configuration: String) throws {
  buildDispatchLogger.notice(
    "building CellTunnelPhone Mac Catalyst configuration=\(configuration, privacy: .public)"
  )
  try buildScheme(
    scheme: "CellTunnelPhone",
    configuration: configuration,
    destination: "generic/platform=macOS,variant=Mac Catalyst",
    platformName: macCatalystPlatformName,
    provision: true
  )
}

func macBuildArtifactPaths(configuration: String, developerID: Bool) -> (agent: URL, provider: URL)
{
  let app = xcodeConfigurationBuildDirectory(
    configuration: configuration,
    platformName: macOSPlatformName
  ).appendingPathComponent(agentAppBundleName)
  let agent = app.appendingPathComponent("Contents/MacOS").appendingPathComponent(agentBinaryName)
  let provider =
    developerID
    ? app.appendingPathComponent(
      "Contents/Library/SystemExtensions/\(tunnelProviderBundleIdentifier).systemextension")
    : app.appendingPathComponent("Contents/PlugIns/CellTunnelTunnelProvider.appex")
  return (agent, provider)
}

private func printBuildArtifactFingerprints(target: BuildTarget, configuration: String) throws {
  let ctlPath = productsDirectory.appendingPathComponent("celltunnelctl").path
  let paths = macBuildArtifactPaths(
    configuration: configuration,
    developerID: ProcessInfo.processInfo.environment["TUIST_DEVELOPER_ID_SIGNING"] == "1")
  buildDispatchLogger.notice(
    """
    build artifacts target=\(target.rawValue, privacy: .public) \
    configuration=\(configuration, privacy: .public)
    """
  )
  try printArtifactFingerprint(label: "celltunnelctl", path: ctlPath)
  if target == .daemon || target == .mac || target == .all {
    try printArtifactFingerprint(label: "CellTunnelAgent", path: paths.agent.path)
  }
  if target == .mac || target == .all {
    let extensionPath = paths.provider.path
    if fileManager.fileExists(atPath: extensionPath) {
      buildDispatchLogger.notice(
        "build artifact present label=CellTunnelTunnelProvider path=\(extensionPath, privacy: .public)"
      )
    } else {
      buildDispatchLogger.notice(
        "build artifact missing label=CellTunnelTunnelProvider path=\(extensionPath, privacy: .public)"
      )
    }
  }
}

private func printArtifactFingerprint(label: String, path: String) throws {
  if !fileManager.fileExists(atPath: path) {
    buildDispatchLogger.notice(
      "build artifact missing label=\(label, privacy: .public) path=\(path, privacy: .public)"
    )
    return
  }
  let result = try capture("shasum", ["-a", "256", path], echoOutput: false)
  if result.status == 0 {
    let line = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    buildDispatchLogger.notice(
      "build artifact fingerprint label=\(label, privacy: .public) line=\(line, privacy: .public)"
    )
  } else {
    buildDispatchLogger.error(
      """
      build artifact shasum failed label=\(label, privacy: .public) \
      status=\(result.status, privacy: .public) output=\(result.output, privacy: .public)
      """
    )
  }
}
