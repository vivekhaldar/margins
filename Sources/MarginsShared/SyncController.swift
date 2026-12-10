#if os(macOS)
import AppKit
#endif
import Foundation
import MarginsCore
import SwiftUI

/// App-level coordinator for Google Drive sync: manages OAuth sign-in, background polling,
/// debounced pushes after autosave, quit flushing, and library index updates.
@MainActor
public final class SyncController: ObservableObject {
    public static let shared = SyncController()

    private static let configKey = "googleDriveOAuthConfig"
    private static let clientSecretAccount = "googleDriveOAuthClientSecret"
    private static let bundledConfig = GoogleOAuthConfig(
        clientID: Bundle.main.object(forInfoDictionaryKey: "MarginsGoogleClientID") as? String ?? "",
        clientSecret: Bundle.main.object(forInfoDictionaryKey: "MarginsGoogleClientSecret") as? String ?? ""
    )
    public var hasBundledOAuthClient: Bool { Self.bundledConfig.isConfigured }
    public var hasOAuthClient: Bool { oauthConfig.usingDefault(Self.bundledConfig).isConfigured }
    private static let onboardingDismissedKey = "syncOnboardingDismissed"
    public static var indexURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Margins", isDirectory: true)
        return support.appendingPathComponent("sync-index.json")
    }

    @Published public var oauthConfig: GoogleOAuthConfig {
        didSet {
            guard oauthConfig != oldValue else { return }
            if (needsSecretMigration || oauthConfig.clientSecret != oldValue.clientSecret),
               !Keychain.set(oauthConfig.clientSecret, for: Self.clientSecretAccount) {
                oauthConfig = oldValue
                lastError = "Margins couldn't save the Google client secret in your login Keychain."
                return
            }
            needsSecretMigration = false
            Self.savePublicConfig(oauthConfig, in: defaults)
            let cfg = oauthConfig.usingDefault(Self.bundledConfig)
            Task { await oauth.updateConfig(cfg) }
        }
    }
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var status: SyncStatus = .disconnected
    @Published public private(set) var index: SyncIndex
    @Published public private(set) var conflictSidecars: [UUID: ConflictSidecar] = [:]
    @Published public private(set) var recentAutoMergeMessage: String?
    @Published public var lastError: String?
    @Published public var isSigningIn = false
    @Published public var showOnboarding = false

    private let defaults: UserDefaults
    private var needsSecretMigration = false
    private let oauth: GoogleOAuthClient
    private let backend: GoogleDriveBackend
    private let engine: SyncEngine
    private var pollTask: Task<Void, Never>?
    private var autoMergeBannerTask: Task<Void, Never>?
    private var pushTasks: [URL: Task<Void, Never>] = [:]
    private var activeObserver: NSObjectProtocol?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loadedConfig: GoogleOAuthConfig
        var migrationError: String?
        if let data = defaults.data(forKey: Self.configKey),
           let decoded = try? JSONDecoder().decode(GoogleOAuthConfig.self, from: data) {
            loadedConfig = decoded
            if decoded.clientSecret.isEmpty {
                loadedConfig.clientSecret = Keychain.get(Self.clientSecretAccount) ?? ""
            } else if Keychain.set(decoded.clientSecret, for: Self.clientSecretAccount) {
                Self.savePublicConfig(decoded, in: defaults)
            } else {
                migrationError = "Margins couldn't move the Google client secret from preferences to your login Keychain."
            }
        } else {
            loadedConfig = GoogleOAuthConfig()
        }
        self.oauthConfig = loadedConfig
        self.lastError = migrationError
        self.needsSecretMigration = migrationError != nil
        let tokenStore = KeychainTokenStore()
        self.oauth = GoogleOAuthClient(config: loadedConfig.usingDefault(Self.bundledConfig), tokenStore: tokenStore)
        self.backend = GoogleDriveBackend(oauth: oauth)
        self.index = SyncIndex.load(from: Self.indexURL)
        self.engine = SyncEngine(
            backend: backend,
            documentsFolder: AppState.documentsFolder,
            indexURL: Self.indexURL,
            hostName: PlatformRuntime.services.deviceDisplayName
        )

        let connected = tokenStore.load() != nil
        self.isConnected = connected
        self.status = connected ? .synced(index.lastSyncedAt) : .disconnected
        self.showOnboarding = !connected && !defaults.bool(forKey: Self.onboardingDismissedKey)
        for entry in index.entries.values where entry.state == .conflict {
            if let sidecar = engine.baseStore.loadConflict(for: entry.docID) {
                self.conflictSidecars[entry.docID] = sidecar
            }
        }

        Task { [weak self] in
            guard let self else { return }
            await self.engine.setCanOverwriteLocalFile { docID, url in
                await MainActor.run {
                    PlatformRuntime.syncDocumentHost?.canSyncOverwriteLocalFile(docID: docID, url: url) ?? true
                }
            }
            await self.engine.setPrepareLocalOverwrite { docID, url, data in
                await MainActor.run {
                    PlatformRuntime.syncDocumentHost?.prepareSyncOverwrite(docID: docID, url: url, data: data) ?? true
                }
            }
            await self.engine.setWillWriteLocalFile { url, data in
                await MainActor.run {
                    PlatformRuntime.syncDocumentHost?.markSelfWrite(at: url, data: data)
                }
            }
            await self.engine.setEventHandler { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.handle(event)
                }
            }
            if connected {
                self.startBackgroundPolling()
                await self.syncNow()
            } else {
                _ = await self.engine.scanLocalLibrary()
            }
        }

        #if os(macOS)
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isConnected else { return }
                await self.syncNow()
            }
        }
        #endif
    }

    deinit {
        pollTask?.cancel()
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    // MARK: - Connection

    public func connectGoogleDrive() {
        guard !isSigningIn else { return }
        guard hasOAuthClient else {
            lastError = "Enter a Google OAuth Client ID in Settings → Sync first."
            return
        }
        isSigningIn = true
        lastError = nil

        Task {
            do {
                await oauth.updateConfig(oauthConfig.usingDefault(Self.bundledConfig))
                let auth = try await PlatformRuntime.services.authenticateGoogleOAuth(oauth: oauth)
                _ = try await oauth.exchangeCode(auth.code, redirectURI: auth.redirectURI, codeVerifier: auth.codeVerifier)

                isConnected = true
                isSigningIn = false
                dismissOnboarding()

                let uploadExisting = promptInitialUploadIfNeeded()
                startBackgroundPolling()
                _ = await engine.syncAll(uploadExistingLocal: uploadExisting)
            } catch {
                PlatformRuntime.services.cancelGoogleOAuth()
                isSigningIn = false
                lastError = error.localizedDescription
            }
        }
    }

    public func cancelSignIn() {
        PlatformRuntime.services.cancelGoogleOAuth()
        isSigningIn = false
    }

    public func disconnectGoogleDrive() {
        pollTask?.cancel()
        pollTask = nil
        for task in pushTasks.values { task.cancel() }
        pushTasks.removeAll()
        isConnected = false
        status = .disconnected
        Task {
            await oauth.disconnect()
            await engine.resetSyncState()
        }
    }

    public func dismissOnboarding() {
        showOnboarding = false
        defaults.set(true, forKey: Self.onboardingDismissedKey)
    }

    // MARK: - Syncing

    public func syncNow() async {
        guard isConnected else { return }
        _ = await engine.syncAll()
    }

    public func schedulePush(for url: URL) {
        let standardized = url.standardizedFileURL
        guard isConnected, isInSyncedLibrary(standardized) else { return }
        pushTasks[standardized]?.cancel()
        pushTasks[standardized] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.pushTasks[standardized] = nil
            _ = await self.engine.pushDocument(at: standardized)
        }
    }

    /// Flushes any pending debounced uploads before the app terminates.
    public func flushPendingPushes() async {
        guard isConnected else { return }
        let pendingURLs = Array(pushTasks.keys)
        for task in pushTasks.values { task.cancel() }
        pushTasks.removeAll()
        for url in pendingURLs {
            _ = await engine.pushDocument(at: url)
        }
    }

    public func isInSyncedLibrary(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL == AppState.documentsFolder.standardizedFileURL
    }

    public func entry(for docID: UUID) -> SyncEntry? {
        index.entry(for: docID)
    }

    public func refreshLocalLibrary() {
        Task { _ = await engine.scanLocalLibrary() }
    }

    public func openFromLibrary(_ entry: SyncEntry) async {
        let localURL = entry.localURL(in: AppState.documentsFolder)
        if entry.state != .cloudOnly, FileManager.default.fileExists(atPath: localURL.path) {
            PlatformRuntime.syncDocumentHost?.openSyncedDocument(at: localURL)
            return
        }
        do {
            let downloaded = try await engine.ensureLocal(docID: entry.docID)
            PlatformRuntime.syncDocumentHost?.openSyncedDocument(at: downloaded)
        } catch {
            lastError = "Couldn't download “\(entry.title)”: \(error.localizedDescription)"
        }
    }

    public func clearConflict(for docID: UUID) {
        conflictSidecars.removeValue(forKey: docID)
        Task { await engine.clearConflict(for: docID) }
    }

    public func conflictSidecar(for docID: UUID) -> ConflictSidecar? {
        conflictSidecars[docID] ?? engine.baseStore.loadConflict(for: docID)
    }

    public func updateConflictHunks(for docID: UUID, remainingIDs: Set<UUID>, remainingIndices: [UUID: Int] = [:]) {
        guard var sidecar = conflictSidecar(for: docID) else { return }
        sidecar.hunks = sidecar.hunks.compactMap { hunk in
            guard remainingIDs.contains(hunk.id) else { return nil }
            var updated = hunk
            if let newIndex = remainingIndices[hunk.id] {
                updated.blockIndex = newIndex
            }
            return updated
        }
        if sidecar.hunks.isEmpty {
            conflictSidecars.removeValue(forKey: docID)
            engine.baseStore.removeConflict(for: docID)
        } else {
            conflictSidecars[docID] = sidecar
            engine.baseStore.saveConflict(sidecar)
        }
    }

    public func completeConflictResolution(for docID: UUID, resolvedDocument: MarginsDocument) async {
        conflictSidecars.removeValue(forKey: docID)
        do {
            _ = try await engine.completeConflictResolution(for: docID, resolvedDocument: resolvedDocument)
        } catch {
            lastError = "Couldn't complete conflict resolution: \(error.localizedDescription)"
        }
    }

    public func moveToSyncedLibrary(state: AppState) {
        let source = state.fileURL.standardizedFileURL
        guard !isInSyncedLibrary(source) else { return }
        Task {
            await state.flushAndSave(includeEmpty: true)
            let stem = source.deletingPathExtension().lastPathComponent
            let dest = AppState.uniqueURL(named: stem)
            do {
                try FileManager.default.copyItem(at: source, to: dest)
                let srcMD = source.deletingPathExtension().appendingPathExtension("md")
                let dstMD = dest.deletingPathExtension().appendingPathExtension("md")
                if FileManager.default.fileExists(atPath: srcMD.path) {
                    try? FileManager.default.copyItem(at: srcMD, to: dstMD)
                }
                state.open(dest)
                if isConnected {
                    _ = await engine.pushDocument(at: dest)
                }
            } catch {
                lastError = "Couldn't copy to Margins Library: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Private

    private func startBackgroundPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                guard !Task.isCancelled, let self, self.isConnected else { break }
                _ = await self.engine.syncAll()
            }
        }
    }

    private func promptInitialUploadIfNeeded() -> Bool {
        let existing = ((try? FileManager.default.contentsOfDirectory(at: AppState.documentsFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == MarginsDocument.fileExtension }
        guard !existing.isEmpty else { return true }
        return PlatformRuntime.services.confirmInitialDriveUpload(localDocumentCount: existing.count)
    }

    private func handle(_ event: SyncEvent) {
        switch event {
        case .statusChanged(let newStatus):
            status = newStatus
        case .indexUpdated(let newIndex):
            index = newIndex
        case .documentPulled(_, let url):
            PlatformRuntime.syncDocumentHost?.reloadOpenDocumentIfNeeded(at: url)
        case .documentAutoMerged:
            recentAutoMergeMessage = "Merged changes from Drive"
            autoMergeBannerTask?.cancel()
            autoMergeBannerTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled else { return }
                self?.recentAutoMergeMessage = nil
            }
        case .conflictCreated:
            break
        case .conflictsUpdated(let docID, let hunks):
            if hunks.isEmpty {
                conflictSidecars.removeValue(forKey: docID)
                PlatformRuntime.syncDocumentHost?.syncConflictsUpdated(for: docID, sidecar: nil)
            } else if let sidecar = engine.baseStore.loadConflict(for: docID) {
                conflictSidecars[docID] = sidecar
                PlatformRuntime.syncDocumentHost?.syncConflictsUpdated(for: docID, sidecar: sidecar)
            }
        }
    }

    private static func savePublicConfig(_ config: GoogleOAuthConfig, in defaults: UserDefaults) {
        var publicConfig = config
        publicConfig.clientSecret = ""
        if let data = try? JSONEncoder().encode(publicConfig) {
            defaults.set(data, forKey: configKey)
        }
    }
}

public extension Notification.Name {
    static let marginsOpenLibraryPicker = Notification.Name("com.vivekhaldar.margins.openLibraryPicker")
}
