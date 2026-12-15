import Foundation
import MarginsCore
@testable import MarginsShared

/// Records every platform call AppState makes instead of touching AppKit, the pasteboard or notifications.
@MainActor
final class RecordingPlatformServices: PlatformServices {
    struct Notification {
        var documentURL: URL
        var step: Int
        var intentID: UUID?
        var threadID: UUID?
        var outcome: AgentNotificationOutcome
        var wasCancelled: Bool
        var isDocumentFocused: Bool
    }

    var focused = false
    var appearances: [AppearanceMode] = []
    var notifications: [Notification] = []
    var preparedNotifications = 0
    var openedURLs: [URL] = []

    var deviceDisplayName: String { "Test Mac" }
    func openURL(_ url: URL) { openedURLs.append(url) }
    func copyStringToPasteboard(_ string: String) {}
    func copyHTMLAndTextToPasteboard(html: String, plainText: String) {}
    func revealDirectory(_ url: URL) {}
    func applyAppearance(_ mode: AppearanceMode) { appearances.append(mode) }
    func noteRecentDocument(_ url: URL) {}
    func authenticateGoogleOAuth(oauth: GoogleOAuthClient) async throws -> OAuthAuthorizationResult {
        throw CancellationError()
    }
    func cancelGoogleOAuth() {}
    func confirmInitialDriveUpload(localDocumentCount: Int) -> Bool { false }
    func prepareAgentNotifications() { preparedNotifications += 1 }
    func isDocumentFocused(at url: URL) -> Bool { focused }
    func notifyAgentOutcome(documentURL: URL, step: Int, intentID: UUID?, threadID: UUID?,
                            outcome: AgentNotificationOutcome, wasCancelled: Bool, isDocumentFocused: Bool) {
        notifications.append(Notification(documentURL: documentURL, step: step, intentID: intentID, threadID: threadID,
                                          outcome: outcome, wasCancelled: wasCancelled, isDocumentFocused: isDocumentFocused))
    }
}

/// An isolated AppState: scratch defaults, project-folder store and untitled document in a temp directory.
@MainActor
struct AppStateFixture {
    let state: AppState
    let defaults: UserDefaults
    let services: RecordingPlatformServices
    let directory: URL
    private let suiteName: String

    init(seed: (UserDefaults) -> Void = { _ in }) {
        suiteName = "margins-app-selftest-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        seed(defaults)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        services = RecordingPlatformServices()
        PlatformRuntime.services = services
        state = AppState(untitledURL: directory.appendingPathComponent("Untitled.margins"), defaults: defaults,
                         projectFolderStore: ProjectFolderStore(fileURL: directory.appendingPathComponent("project-folders.json")))
    }

    func tearDown() {
        state.fileWatcher?.stop()
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }
}

func instruction(step: Int, text: String = "Tighten the intro", status: Intent.Status = .working) -> Intent {
    Intent(step: step, text: text, status: status, provider: "Test")
}
