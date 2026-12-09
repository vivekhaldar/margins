import Foundation

/// Tracks live editor/save dirty state so external or sync-triggered reloads never clobber active typing.
public struct ExternalReloadGuard: Equatable, Sendable {
    public var hasUnflushedEditorEdits = false
    public var hasPendingSave = false
    public var lastEditorInputAt: Date?
    public var pendingExternalURL: URL?
    public var pendingExternalDocument: MarginsDocument?
    public var lastLoadedDocument: MarginsDocument?
    public var recentInputWindow: TimeInterval

    public init(recentInputWindow: TimeInterval = 2.0) {
        self.recentInputWindow = recentInputWindow
    }

    public func hasUnsavedLocalEdits(now: Date = Date()) -> Bool {
        if hasUnflushedEditorEdits || hasPendingSave { return true }
        if let last = lastEditorInputAt, now.timeIntervalSince(last) < recentInputWindow { return true }
        return false
    }

    public mutating func noteEditorDirty(_ dirty: Bool, now: Date = Date()) {
        if dirty || hasUnflushedEditorEdits { lastEditorInputAt = now }
        hasUnflushedEditorEdits = dirty
    }

    public mutating func shouldReloadImmediately(for url: URL,
                                                 document: MarginsDocument? = nil,
                                                 busy: Bool,
                                                 previewing: Bool,
                                                 now: Date = Date()) -> Bool {
        guard !busy, !previewing else { return false }
        if hasUnsavedLocalEdits(now: now) {
            pendingExternalURL = url.standardizedFileURL
            pendingExternalDocument = document
            return false
        }
        pendingExternalURL = nil
        pendingExternalDocument = nil
        return true
    }

    public mutating func clearPendingExternalChange() {
        pendingExternalURL = nil
        pendingExternalDocument = nil
    }

    public mutating func resetForDocumentSwitch() {
        hasUnflushedEditorEdits = false
        hasPendingSave = false
        lastEditorInputAt = nil
        pendingExternalURL = nil
        pendingExternalDocument = nil
        lastLoadedDocument = nil
    }
}
