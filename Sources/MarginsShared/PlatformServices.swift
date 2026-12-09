import Foundation
import MarginsCore
#if os(iOS)
import UIKit
#endif

/// Result of a platform OAuth sign-in flow before exchanging the authorization code for tokens.
public struct OAuthAuthorizationResult: Sendable {
    public let code: String
    public let redirectURI: String
    public let codeVerifier: String

    public init(code: String, redirectURI: String, codeVerifier: String) {
        self.code = code
        self.redirectURI = redirectURI
        self.codeVerifier = codeVerifier
    }
}

/// Platform-specific UI/OS services injected by `Margins` (macOS) or `MarginsIPad` (iPadOS).
@MainActor
public protocol PlatformServices: AnyObject {
    var deviceDisplayName: String { get }
    func openURL(_ url: URL)
    func copyStringToPasteboard(_ string: String)
    func copyHTMLAndTextToPasteboard(html: String, plainText: String)
    func revealDirectory(_ url: URL)
    func applyAppearance(_ mode: AppearanceMode)
    func noteRecentDocument(_ url: URL)
    func authenticateGoogleOAuth(oauth: GoogleOAuthClient) async throws -> OAuthAuthorizationResult
    func cancelGoogleOAuth()
    func confirmInitialDriveUpload(localDocumentCount: Int) -> Bool
    func prepareAgentNotifications()
    func isDocumentFocused(at url: URL) -> Bool
    func notifyAgentOutcome(
        documentURL: URL,
        step: Int,
        intentID: UUID?,
        threadID: UUID?,
        outcome: AgentNotificationOutcome,
        wasCancelled: Bool,
        isDocumentFocused: Bool
    )
}

/// Document-window callbacks registered by the platform shell so `SyncController` stays UI-agnostic.
@MainActor
public protocol SyncDocumentHost: AnyObject {
    func openSyncedDocument(at url: URL)
    func reloadOpenDocumentIfNeeded(at url: URL)
    func canSyncOverwriteLocalFile(docID: UUID, url: URL) -> Bool
    func prepareSyncOverwrite(docID: UUID, url: URL, data: Data) -> Bool
    func markSelfWrite(at url: URL, data: Data)
    func syncConflictsUpdated(for docID: UUID, sidecar: ConflictSidecar?)
}

/// Global holder for platform services and the active document host.
@MainActor
public enum PlatformRuntime {
    public static var services: any PlatformServices = DefaultPlatformServices()
    public static weak var syncDocumentHost: (any SyncDocumentHost)?
}

@MainActor
final class DefaultPlatformServices: PlatformServices {
    var deviceDisplayName: String {
        #if os(iOS)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #endif
    }

    func openURL(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url)
        #endif
    }

    func copyStringToPasteboard(_ string: String) {
        #if os(iOS)
        UIPasteboard.general.string = string
        #endif
    }

    func copyHTMLAndTextToPasteboard(html: String, plainText: String) {
        #if os(iOS)
        UIPasteboard.general.setItems([
            ["public.html": Data(html.utf8), "public.utf8-plain-text": plainText]
        ])
        #endif
    }

    func revealDirectory(_ url: URL) {}
    func applyAppearance(_ mode: AppearanceMode) {}
    func noteRecentDocument(_ url: URL) {}

    func authenticateGoogleOAuth(oauth: GoogleOAuthClient) async throws -> OAuthAuthorizationResult {
        throw SyncError.missingConfiguration("OAuth sign-in handler is not registered for this platform.")
    }

    func cancelGoogleOAuth() {}
    func confirmInitialDriveUpload(localDocumentCount: Int) -> Bool { true }
    func prepareAgentNotifications() {}
    func isDocumentFocused(at url: URL) -> Bool { true }

    func notifyAgentOutcome(
        documentURL: URL,
        step: Int,
        intentID: UUID?,
        threadID: UUID?,
        outcome: AgentNotificationOutcome,
        wasCancelled: Bool,
        isDocumentFocused: Bool
    ) {}
}
