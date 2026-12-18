import Foundation
import MarginsCore

/// Per-document trust for live apps (`<figure data-app>`). Trust is stored on this machine, keyed by
/// document id, never in the file: documents created in Margins start trusted, while opened or received
/// files stay inert until the author turns trust on.
public extension AppState {
    static let liveAppTrustKey = "liveAppTrustedDocuments"
    static let liveAppTrustLimit = 5_000

    private var trustedLiveAppDocuments: [String] { defaults.stringArray(forKey: Self.liveAppTrustKey) ?? [] }

    func isLiveAppTrusted(_ id: UUID) -> Bool { trustedLiveAppDocuments.contains(id.uuidString) }

    func trustLiveApps(for id: UUID, _ trusted: Bool = true) {
        var ids = trustedLiveAppDocuments.filter { $0 != id.uuidString }
        if trusted { ids.append(id.uuidString) }
        defaults.set(Array(ids.suffix(Self.liveAppTrustLimit)), forKey: Self.liveAppTrustKey)
    }

    /// Whether the current document's live apps run. Setting it re-renders the apps immediately.
    var liveAppsTrusted: Bool {
        get { isLiveAppTrusted(doc.id) }
        set {
            guard newValue != liveAppsTrusted else { return }
            objectWillChange.send()
            trustLiveApps(for: doc.id, newValue)
            Task { await editor.setLiveAppsTrusted(newValue) }
        }
    }
}
