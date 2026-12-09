import AppKit
import Foundation
import MarginsCore
import MarginsShared

@MainActor
final class MacPlatformServices: PlatformServices {
    static let shared = MacPlatformServices()

    private var activeLoopback: LoopbackOAuthServer?

    var deviceDisplayName: String {
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }

    func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func copyStringToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    func copyHTMLAndTextToPasteboard(html: String, plainText: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(html, forType: .html)
        pasteboard.setString(plainText, forType: .string)
    }

    func revealDirectory(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func applyAppearance(_ mode: AppearanceMode) {
        let appearance: NSAppearance?
        switch mode {
        case .system: appearance = nil
        case .light: appearance = NSAppearance(named: .aqua)
        case .dark: appearance = NSAppearance(named: .darkAqua)
        }
        if NSApplication.shared.appearance != appearance {
            NSApplication.shared.appearance = appearance
        }
    }

    func noteRecentDocument(_ url: URL) {
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    func authenticateGoogleOAuth(oauth: GoogleOAuthClient) async throws -> OAuthAuthorizationResult {
        let server = try LoopbackOAuthServer()
        activeLoopback = server
        defer {
            activeLoopback?.close()
            activeLoopback = nil
        }
        let pkce = PKCE()
        let authURL = try await oauth.authorizationURL(redirectURI: server.redirectURI, pkce: pkce)
        NSWorkspace.shared.open(authURL)
        let code = try await server.waitForCode(expectedState: pkce.state, timeout: 300)
        return OAuthAuthorizationResult(code: code, redirectURI: server.redirectURI, codeVerifier: pkce.codeVerifier)
    }

    func cancelGoogleOAuth() {
        activeLoopback?.close()
        activeLoopback = nil
    }

    func confirmInitialDriveUpload(localDocumentCount: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Upload existing documents to Google Drive?"
        alert.informativeText = "Found \(localDocumentCount) local document\(localDocumentCount == 1 ? "" : "s") in ~/Documents/Margins. Margins will upload them to your Drive’s Margins folder and deduplicate by document ID."
        alert.addButton(withTitle: "Upload Existing Documents")
        alert.addButton(withTitle: "Sync New Edits Only")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func prepareAgentNotifications() {
        AgentNotifications.shared.requestAuthorizationIfNeeded()
    }

    func isDocumentFocused(at url: URL) -> Bool {
        DocumentWindows.shared.isFocused(documentURL: url)
    }

    func notifyAgentOutcome(
        documentURL: URL,
        step: Int,
        intentID: UUID?,
        threadID: UUID?,
        outcome: AgentNotificationOutcome,
        wasCancelled: Bool,
        isDocumentFocused: Bool
    ) {
        AgentNotifications.shared.coordinator.notify(
            documentURL: documentURL,
            step: step,
            intentID: intentID,
            threadID: threadID,
            outcome: outcome,
            wasCancelled: wasCancelled,
            isDocumentFocused: isDocumentFocused
        )
    }
}
