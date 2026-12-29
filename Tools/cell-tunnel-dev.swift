#!/usr/bin/env swift
import Foundation

let forwardedArguments = Array(CommandLine.arguments.dropFirst())
let environment = ProcessInfo.processInfo.environment

// MARK: - Launch CellTunnelDev

let binary = environment["SWIFT_MK_BIN"] ?? ".make/swift-mk"
let tool = [
  binary, "toolchain", "run-tool", "--package-path", "Tools", "--product", "CellTunnelDev", "--",
]
var arguments = (tool + forwardedArguments).map { strdup($0) } + [nil]

execv(binary, &arguments)

let message = "Cannot start \(binary). Run make generate. \(String(cString: strerror(errno)))\n"

FileHandle.standardError.write(Data(message.utf8))
throw CocoaError(.executableNotLoadable)
