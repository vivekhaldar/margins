// Delegates to scripts/editor-test-runner.swift (annotations suite).
import Foundation
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
p.arguments = ["swift", "scripts/editor-test-runner.swift", "annotations"] + Array(CommandLine.arguments.dropFirst())
try p.run(); p.waitUntilExit(); exit(p.terminationStatus)
