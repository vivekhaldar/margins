import AuthenticationServices
import Foundation
import MarginsCore
import MarginsShared
import UIKit

@MainActor
final class IPadPlatformServices: NSObject, PlatformServices, ASWebAuthenticationPresentationContextProviding {
    static let shared = IPadPlatformServices()

    private var activeAuthSession: ASWebAuthenticationSession?

    var deviceDisplayName: String { UIDevice.current.name }

    func openURL(_ url: URL) {
        UIApplication.shared.open(url)
    }

    func copyStringToPasteboard(_ string: String) {
        UIPasteboard.general.string = string
    }

    func copyHTMLAndTextToPasteboard(html: String, plainText: String) {
        UIPasteboard.general.setItems([
            ["public.html": html, "public.utf8-plain-text": plainText]
        ])
    }

    func revealDirectory(_ url: URL) {
        // iOS can't open file:// URLs; the Files app accepts the same path under `shareddocuments://`.
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = "shareddocuments"
        guard let filesURL = components?.url else { return }
        UIApplication.shared.open(filesURL)
    }

    func applyAppearance(_ mode: AppearanceMode) {
        let style: UIUserInterfaceStyle = switch mode {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }

    func noteRecentDocument(_ url: URL) {
        IPadLibrary.noteOpened(url)
    }

    func authenticateGoogleOAuth(oauth: GoogleOAuthClient) async throws -> OAuthAuthorizationResult {
        let config = await oauth.config
        guard let callbackScheme = config.reversedClientIDScheme,
              let redirectURI = config.iosRedirectURI else {
            throw SyncError.missingConfiguration(
                "Invalid Google iOS OAuth Client ID (expected an ID ending in .apps.googleusercontent.com)."
            )
        }
        let pkce = PKCE()
        let authURL = try await oauth.authorizationURL(redirectURI: redirectURI, pkce: pkce)

        let callbackURL: URL = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: callbackScheme
            ) { [weak self] url, error in
                Task { @MainActor in
                    self?.activeAuthSession = nil
                    if let error {
                        if (error as NSError).code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                            continuation.resume(throwing: SyncError.cancelled)
                        } else {
                            continuation.resume(throwing: error)
                        }
                        return
                    }
                    guard let url else {
                        continuation.resume(throwing: SyncError.invalidResponse("Missing OAuth callback URL."))
                        return
                    }
                    continuation.resume(returning: url)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeAuthSession = session
            if !session.start() {
                self.activeAuthSession = nil
                continuation.resume(throwing: SyncError.invalidResponse("Could not start Google sign-in session."))
            }
        }

        let code = try GoogleOAuthClient.parseCallbackURL(callbackURL, expectedState: pkce.state).get()
        return OAuthAuthorizationResult(code: code, redirectURI: redirectURI, codeVerifier: pkce.codeVerifier)
    }

    func cancelGoogleOAuth() {
        activeAuthSession?.cancel()
        activeAuthSession = nil
    }

    func confirmInitialDriveUpload(localDocumentCount: Int) -> Bool { true }

    func prepareAgentNotifications() {
        IPadAgentNotifications.shared.requestAuthorizationIfNeeded()
    }

    func isDocumentFocused(at url: URL) -> Bool {
        UIApplication.shared.applicationState == .active
            && IPadDocumentHost.shared.isFocused(documentURL: url)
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
        IPadAgentNotifications.shared.coordinator.notify(
            documentURL: documentURL,
            step: step,
            intentID: intentID,
            threadID: threadID,
            outcome: outcome,
            wasCancelled: wasCancelled,
            isDocumentFocused: isDocumentFocused
        )
    }

    func defaultSyncFolder() -> URL { IPadLibrary.folder }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return activeScene?.windows.first(where: \.isKeyWindow)
            ?? activeScene?.windows.first
            ?? ASPresentationAnchor()
    }
}

@MainActor
final class IPadDocumentHost: SyncDocumentHost {
    static let shared = IPadDocumentHost()

    private var states: [ObjectIdentifier: AppState] = [:]
    private var pendingFocus: [URL: (threadID: UUID?, intentID: UUID?)] = [:]
    weak var activeState: AppState?
    var openInNewScene: ((URL) -> Void)?

    func register(_ state: AppState) {
        states[ObjectIdentifier(state)] = state
        activeState = state
        if let pending = pendingFocus.removeValue(forKey: state.fileURL.standardizedFileURL) {
            reveal(in: state, threadID: pending.threadID, intentID: pending.intentID)
        }
    }

    func unregister(_ state: AppState) {
        states[ObjectIdentifier(state)] = nil
        if activeState === state { activeState = states.values.first }
    }

    func markActive(_ state: AppState) {
        activeState = state
        IPadAgentNotifications.shared.clearNotifications(forDocumentURL: state.fileURL)
        state.pollActiveCloudTasksImmediately(trigger: .focus)
    }

    func isFocused(documentURL url: URL) -> Bool {
        UIApplication.shared.applicationState == .active
            && activeState?.fileURL.standardizedFileURL == url.standardizedFileURL
    }

    func openSyncedDocument(at url: URL) {
        if let existing = state(for: url) {
            activeState = existing
            return
        }
        activeState?.open(url)
    }

    func openInNewWindow(_ url: URL) {
        if let openInNewScene {
            openInNewScene(url)
        } else {
            openSyncedDocument(at: url)
        }
    }

    func focus(_ url: URL, threadID: UUID? = nil, intentID: UUID? = nil) {
        let standardized = url.standardizedFileURL
        if let existing = state(for: standardized) {
            activeState = existing
            reveal(in: existing, threadID: threadID, intentID: intentID)
        } else {
            if threadID != nil || intentID != nil { pendingFocus[standardized] = (threadID, intentID) }
            openSyncedDocument(at: standardized)
        }
    }

    func reloadOpenDocumentIfNeeded(at url: URL) {
        let standardized = url.standardizedFileURL
        for state in states.values where state.fileURL.standardizedFileURL == standardized {
            state.reloadFromExternalChange(standardized)
        }
    }

    func canSyncOverwriteLocalFile(docID: UUID, url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        for state in states.values where state.doc.id == docID || state.fileURL.standardizedFileURL == standardized {
            if state.hasUnsavedLocalEdits || state.busy || state.previewing != nil { return false }
        }
        return true
    }

    func prepareSyncOverwrite(docID: UUID, url: URL, data: Data) -> Bool {
        guard canSyncOverwriteLocalFile(docID: docID, url: url) else { return false }
        markSelfWrite(at: url, data: data)
        return true
    }

    func markSelfWrite(at url: URL, data: Data) {
        let standardized = url.standardizedFileURL
        for state in states.values where state.fileURL.standardizedFileURL == standardized {
            state.fileWatcher?.markSelfWrite(data)
        }
    }

    func syncConflictsUpdated(for docID: UUID, sidecar: ConflictSidecar?) {
        for state in states.values where state.doc.id == docID {
            state.reloadForConflictSync(sidecar: sidecar)
        }
    }

    func flushAll() async {
        for state in states.values {
            await state.editor.flushForSave()
            state.saveNow()
        }
    }

    func reconcileAfterBecomingActive() {
        for state in states.values {
            state.reloadFromExternalChange(state.fileURL)
            state.pollActiveCloudTasksImmediately(trigger: .focus)
        }
    }

    private func state(for url: URL) -> AppState? {
        let standardized = url.standardizedFileURL
        return states.values.first { $0.fileURL.standardizedFileURL == standardized }
    }

    private func reveal(in state: AppState, threadID: UUID?, intentID: UUID?) {
        if let threadID {
            state.openThread(threadID)
        } else if let intentID {
            state.revealedIntentID = intentID
            state.instructionRevealRequest = UUID()
        }
    }
}
