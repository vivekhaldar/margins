import Foundation
@testable import MarginsCore

// Minimal test runner (Command Line Tools lack XCTest and the swift-testing macro plugin).
// Run: swift run MarginsSelfTest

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

runSemanticZoomTests()
runSyncTypingRegressionTests()
runGenerationSchemaTests()
runCoreTests()
runThemeAndSourcesTests()
runOAuthAndWatcherTests()
runSyncTests()
runLibraryScanTests()
runDocumentMergerTests()
runCloudModelTests()
runCopilotCloudModelSelectionTests()
runCloudClientTests()
runCloudPRDeciderTests()
runAmpTests()
runPiProviderTests()
runUpdaterTests()
runQuitKeyGuardTests()
runAgentNotificationEngineTests()
#if os(macOS)
runCLIProvidersTests()
#endif
runCopilotCloudLifecycleTests()
runAmpCloudFormatTests()
runSyncBaseStoreTests()
runThemeLoadingTests()
runHTMLBlockMergerTests()
runWordLevelMergerTests()
runLiveAppsTests()
runDocFirstTests()

print(failures == 0 ? "✓ \(passes) checks passed" : "\(failures) failed, \(passes) passed")
exit(failures == 0 ? 0 : 1)
