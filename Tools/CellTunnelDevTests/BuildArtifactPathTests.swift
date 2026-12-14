//
//  BuildArtifactPathTests.swift
//  CellTunnelDevTests
//
//  Created by Alexander Goodkind <alex@goodkind.io> on 2026-12-13.
//  Copyright © 2026, all rights reserved.
//

import Foundation
import Testing

@testable import CellTunnelDev

// MARK: - BuildArtifactPathTests

struct BuildArtifactPathTests {
  @Test func developerIDBuildReportsTheEmbeddedSystemExtension() {
    let paths = macBuildArtifactPaths(configuration: "Release", developerID: true)
    let contents = productsDirectory.appendingPathComponent("Release/CellTunnelAgent.app/Contents")
    let provider = contents.appendingPathComponent(
      "Library/SystemExtensions/io.goodkind.CellTunnel.Agent.TunnelProvider.systemextension")

    #expect(paths.agent.path == contents.appendingPathComponent("MacOS/CellTunnelAgent").path)
    #expect(paths.provider.path == provider.path)
  }

  @Test func distributionBuildReportsTheEmbeddedAppExtension() {
    let paths = macBuildArtifactPaths(configuration: "Release", developerID: false)
    let provider = productsDirectory.appendingPathComponent(
      "Release/CellTunnelAgent.app/Contents/PlugIns/CellTunnelTunnelProvider.appex")

    #expect(paths.provider.path == provider.path)
  }
}
