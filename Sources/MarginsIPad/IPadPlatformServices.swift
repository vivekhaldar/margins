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

    func revealDirectory(_ url: URL) {}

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
        UserDefaults.standard.set(url, forKey: "ipadLastDocument")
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

    func prepareAgentNotifications() {}

    func isDocumentFocused(at url: URL) -> Bool {
        UIApplication.shared.applicationState == .active
            && IPadDocumentHost.shared.activeState?.fileURL.standardizedFileURL == url.standardizedFileURL
    }

    func notifyAgentOutcome(
        documentURL: URL,
        step: Int,
        intentID: UUID?,
        threadID: UUID?,
        outcome: AgentNotificationOutcome,
        wasCancelled: Bool,
        isDocumentFocused: Bool
    ) {}

    func defaultSyncFolder() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("Margins Library", isDirectory: true)
    }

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

    weak var activeState: AppState?

    func openSyncedDocument(at url: URL) {
        activeState?.open(url)
    }

    func reloadOpenDocumentIfNeeded(at url: URL) {
        guard let activeState,
              activeState.fileURL.standardizedFileURL == url.standardizedFileURL else { return }
        activeState.reloadFromExternalChange(url)
    }

    func canSyncOverwriteLocalFile(docID: UUID, url: URL) -> Bool {
        guard let activeState,
              activeState.doc.id == docID || activeState.fileURL.standardizedFileURL == url.standardizedFileURL else { return true }
        return !(activeState.hasUnsavedLocalEdits || activeState.busy || activeState.previewing != nil)
    }

    func prepareSyncOverwrite(docID: UUID, url: URL, data: Data) -> Bool {
        guard canSyncOverwriteLocalFile(docID: docID, url: url) else { return false }
        markSelfWrite(at: url, data: data)
        return true
    }

    func markSelfWrite(at url: URL, data: Data) {
        guard let activeState,
              activeState.fileURL.standardizedFileURL == url.standardizedFileURL else { return }
        activeState.fileWatcher?.markSelfWrite(data)
    }

    func syncConflictsUpdated(for docID: UUID, sidecar: ConflictSidecar?) {
        guard let activeState, activeState.doc.id == docID else { return }
        activeState.reloadForConflictSync(sidecar: sidecar)
    }
}
