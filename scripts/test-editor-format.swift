// Delegates to scripts/editor-test-runner.swift (format suite).
import Foundation
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
p.arguments = ["swift", "scripts/editor-test-runner.swift", "format"] + Array(CommandLine.arguments.dropFirst())
try p.run(); p.waitUntilExit(); exit(p.terminationStatus)
