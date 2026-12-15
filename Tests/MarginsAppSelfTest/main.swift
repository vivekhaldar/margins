import Foundation
@testable import MarginsShared

// App-layer self-test for MarginsShared (AppState and its extensions, theme store, typography helpers).
// Command Line Tools lack XCTest, so like MarginsSelfTest this is a plain executable.
// Run: swift run MarginsAppSelfTest
//
// Every test builds AppState with a throwaway UserDefaults suite, project-folder store and untitled URL in a
// temporary directory, and installs RecordingPlatformServices, so nothing touches the author's settings.

var failures = 0
var passes = 0

func check(_ cond: @autoclosure () throws -> Bool, _ msg: String, line: Int = #line) {
    do {
        if try cond() { passes += 1 } else { failures += 1; print("✗ line \(line): \(msg)") }
    } catch {
        failures += 1; print("✗ line \(line): \(msg) threw \(error)")
    }
}

func test(_ name: String, _ body: () throws -> Void) {
    do { try body() } catch { failures += 1; print("✗ \(name) threw \(error)") }
}

MainActor.assumeIsolated {
    runAppStatePreferencesTests()
    runAppStateTargetTests()
    runAppStateAgentTests()
    runSharedUtilitiesTests()
}

print(failures == 0 ? "✓ \(passes) app-layer checks passed" : "\(failures) failed, \(passes) passed")
exit(failures == 0 ? 0 : 1)
