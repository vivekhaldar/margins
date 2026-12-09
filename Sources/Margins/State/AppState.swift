import AppKit
import Combine
import Foundation
import MarginsCore
import SwiftUI

/// A tool call waiting for the author's go-ahead, shown on its instruction card.
struct PermissionAsk: Identifiable {
    let request: PermissionRequest
    let step: Int
    let resume: (PermissionDecision) -> Void
    var id: String { request.id }
}

struct PendingInfo: Equatable {
    var total = 0
    var byStep: [Int: Int] = [:]
    var selected = 0
}

@MainActor
final class AppState: ObservableObject {
    @Published var doc = MarginsDocument() { didSet { scheduleThreads(); refreshSemanticZoomWordCount() } }
    @Published var fileURL: URL
    @Published var pending = PendingInfo() { didSet { scheduleThreads() } }
    @Published var inFlight = 0 { didSet { if inFlight != oldValue { notifyInterruptibleAgentsChanged() } } }
    @Published var previewing: Version?
    @Published var showHistory = false
    @Published var showOutline = true {
        didSet {
            defaults.set(showOutline, forKey: "showOutline")
            let on = showOutline
            Task { await editor.setOutline(on) }
        }
    }
    @Published var hoveredStep: Int?
    /// A provenance inspector can reveal the exact instruction that produced a range.
    @Published var revealedIntentID: UUID?
    @Published var instructionRevealRequest = UUID()
    /// What the backend agent may do (web, commands, files). Persisted.
    @Published var toolPolicy: AgentToolPolicy = .research {
        didSet { defaults.set(toolPolicy.rawValue, forKey: "toolPolicy") }
    }
    /// Latest reasoning/narration per working instruction (not persisted).
    @Published var liveThought: [Int: String] = [:] { didSet { scheduleThreads() } }
    /// Tool calls awaiting approval, per instruction step.
    @Published var permissionAsks: [Int: PermissionAsk] = [:] { didSet { scheduleThreads() } }
    var threadsPush: Task<Void, Never>?
    var lastThreadsJSON = ""
    var running: [Int: Task<Void, Never>] = [:] { didSet { if running.count != oldValue.count { notifyInterruptibleAgentsChanged() } } }
    var documentSessionID = UUID()
    var activeRunIDs: [Int: UUID] = [:]
    var lastRunsJSON = ""
    /// Steps whose next thought starts a fresh paragraph (a tool call happened since the last one).
    var thoughtBreak: Set<Int> = []
    @Published var lastError: String?
    @Published var semanticZoomStop: SemanticZoomStop = .full
    @Published var semanticZoomLoading = false {
        didSet { if semanticZoomLoading != oldValue { notifyInterruptibleAgentsChanged() } }
    }
    @Published var semanticZoomError: String?
    @Published var semanticZoomWordCount = 0
    @Published var semanticZoomSourceWordCount = 0
    @Published var semanticZoomStartedAt: Date?
    @Published var semanticZoomStatus: String?
    @Published var semanticZoomHTML: String?
    var semanticZoomTask: Task<Void, Never>?
    var semanticZoomRequestID = UUID()
    var semanticZoomAnchorHeading: String?
    var semanticZoomCache = SemanticZoomCache()

    @Published var providers: [ProviderConfig] { didSet { persistProviders(); reconcileAgentTarget() } }
    @Published var agentTarget: AgentTarget { didSet { agentTargetChanged(from: oldValue) } }
    var lastLocalProviderID: UUID {
        didSet { if lastLocalProviderID != oldValue { defaults.set(lastLocalProviderID.uuidString, forKey: "activeProvider") } }
    }
    var lastCloudBackend: CloudBackend {
        didSet { if lastCloudBackend != oldValue { defaults.set(lastCloudBackend.rawValue, forKey: "lastCloudBackend") } }
    }
    @Published var enabledCloudBackends: Set<CloudBackend> {
        didSet {
            guard enabledCloudBackends != oldValue else { return }
            defaults.set(CloudBackend.allCases.filter(enabledCloudBackends.contains).map(\.rawValue), forKey: "enabledCloudBackends")
            reconcileAgentTarget()
        }
    }
    @Published var models: [UUID: [ModelInfo]] = [:]
    @Published private(set) var zoom: Double = 1.0
    @Published var fontPreferences: FontPreferences {
        didSet {
            guard fontPreferences != oldValue else { return }
            persistFontPreferences()
            applyFontsToEditor()
        }
    }
    // Theme state (logic in AppState+Theme.swift)
    @Published var selectedThemeID = MarginsTheme.defaultID {
        didSet {
            guard selectedThemeID != oldValue else { return }
            defaults.set(selectedThemeID, forKey: "selectedThemeID")
            applyThemeToEditor()
        }
    }
    @Published var appearanceMode = AppearanceMode.system {
        didSet {
            guard appearanceMode != oldValue else { return }
            defaults.set(appearanceMode.rawValue, forKey: "appearanceMode")
            applyAppearance()
        }
    }
    /// The window's effective appearance (system or forced), reported by ContentView.
    @Published var effectiveColorScheme = ThemeColorScheme.light {
        didSet { if effectiveColorScheme != oldValue { applyThemeToEditor() } }
    }
    var themeObserver: AnyCancellable?
    // Zen Mode state (logic in AppState+Zen.swift); zenMode is per window, the options persist.
    @Published var zenMode = false { didSet { if zenMode != oldValue { zenModeChanged() } } }
    @Published var zenTypewriter = false { didSet { persistZenPreferences(changed: zenTypewriter != oldValue) } }
    @Published var zenParagraphFocus = false { didSet { persistZenPreferences(changed: zenParagraphFocus != oldValue) } }
    var zenRestoreHistory = false
    /// Unsent instruction text; lives here so it survives the instruction pane being hidden (Zen Mode).
    @Published var composerDraft = ""

    let editor = EditorBridge()
    var instances: [UUID: (config: ProviderConfig, provider: ModelProvider)] = [:]
    let defaults: UserDefaults
    var saveTask: Task<Void, Never>?
    var reloadGuard = ExternalReloadGuard() {
        didSet {
            if pendingExternalChangeURL != reloadGuard.pendingExternalURL {
                pendingExternalChangeURL = reloadGuard.pendingExternalURL
            }
        }
    }
    var hasUnsavedLocalEdits: Bool { reloadGuard.hasUnsavedLocalEdits() }
    @Published private(set) var pendingExternalChangeURL: URL?
    @Published var externalConflictHunks: [ConflictHunk] = []
    private var settingsObserver: NSObjectProtocol?
    private var projectFolderObserver: NSObjectProtocol?
    let projectFolderStore: ProjectFolderStore
    var fileWatcher: FileChangeWatcher?
    @Published var projectFolderRevision = 0

    // Cloud agent state: Copilot (logic in AppState+CloudAgents.swift)
    @Published var cloudRepo = ""
    @Published var cloudBaseRef = "main"
    /// Settings › Copilot Cloud › Pull requests. Defaults to `.auto` even when the legacy
    /// "cloudDefaultCreatePR" switch was on: Auto still opens a PR for code-change instructions.
    @Published var cloudPRPolicy: CloudPRPolicy {
        didSet {
            guard cloudPRPolicy != oldValue else { return }
            defaults.set(cloudPRPolicy.rawValue, forKey: "cloudPRPolicy")
        }
    }
    /// Copilot Cloud model ID for the next launch; empty = GitHub's server-side default.
    @Published var cloudModel = ""
    @Published var cloudDefaultModel: String {
        didSet {
            guard cloudDefaultModel != oldValue else { return }
            defaults.set(cloudDefaultModel, forKey: "cloudDefaultModel")
            if cloudModel == oldValue { cloudModel = cloudDefaultModel }
        }
    }
    @Published var cloudAuthStatus: CopilotCloudAuthStatus?
    @Published var cloudDirtyFilesCount = 0
    @Published var cloudLogs: [UUID: String] = [:]
    @Published var cloudStreamingIntentIDs: Set<UUID> = []
    var cloudPollTasks: [UUID: Task<Void, Never>] = [:]
    var cloudLogTasks: [UUID: Task<Void, Never>] = [:]
    var cloudNotifiedAttention: Set<UUID> = []
    let cloudClient = CopilotCloudClient()
    // Amp Cloud state (logic in AppState+AmpCloud.swift); `cloudRepo` doubles as the Amp project.
    @Published var ampDetached = false
    @Published var ampDefaultDetached: Bool {
        didSet {
            guard ampDefaultDetached != oldValue else { return }
            defaults.set(ampDefaultDetached, forKey: "ampDefaultDetached")
            if ampDetached == oldValue { ampDetached = ampDefaultDetached }
        }
    }
    @Published var ampAuthStatus: AmpPreflightStatus?
    var ampStreamTasks: [UUID: Task<Void, Never>] = [:] {
        didSet { if ampStreamTasks.count != oldValue.count { notifyInterruptibleAgentsChanged() } }
    }
    /// Local runs, live Amp streams, and semantic zoom generation that must finish before an update restart.
    var interruptibleAgentCount: Int {
        max(inFlight, running.count) + ampStreamTasks.count + (semanticZoomLoading ? 1 : 0)
    }

    private func notifyInterruptibleAgentsChanged() {
        NotificationCenter.default.post(name: .marginsInterruptibleAgentsChanged, object: self)
    }
    let ampSerializer = AmpTurnSerializer()
    /// Shared by every window so the key is read from `pass` (and pinentry shown) at most once per launch.
    static let sharedAmpClient = AmpCloudClient()

    init(restoreLastDocument: Bool = false, untitledURL: URL? = nil, defaults: UserDefaults = .standard,
         projectFolderStore: ProjectFolderStore = .shared) {
        self.defaults = defaults
        self.projectFolderStore = projectFolderStore
        let ud = defaults
        var list = ProviderConfig.defaults
        if let data = ud.data(forKey: "providers"),
           let stored = try? JSONDecoder().decode([ProviderConfig].self, from: data), !stored.isEmpty {
            list = stored
        }
        let saved = ud.string(forKey: "activeProvider").flatMap(UUID.init(uuidString:))
        let local = AgentTarget.localFallback(preferred: saved, providers: list) ?? list[0].id
        providers = list
        lastLocalProviderID = local
        agentTarget = .local(local)
        lastCloudBackend = ud.string(forKey: "lastCloudBackend").flatMap(CloudBackend.init(rawValue:)) ?? .copilot
        enabledCloudBackends = Self.readEnabledCloudBackends(ud)
        cloudPRPolicy = Self.readCloudPRPolicy(ud)
        let detached = ud.bool(forKey: "ampDefaultDetached")
        let model = ud.string(forKey: "cloudDefaultModel") ?? ""
        ampDefaultDetached = detached
        cloudDefaultModel = model
        ampDetached = detached
        cloudModel = model
        if let data = ud.data(forKey: "fontPreferences"),
           let storedFonts = try? JSONDecoder().decode(FontPreferences.self, from: data) {
            fontPreferences = storedFonts
        } else {
            fontPreferences = FontPreferences()
        }
        fileURL = untitledURL ?? Self.newUntitledURL()

        editor.onMessage = { [weak self] type, body in self?.handle(type, body) }
        editor.assetLookup = { [weak self] id in self?.doc.assets[id] }
        editor.onAddAsset = { [weak self] data, mime in self?.doc.addAsset(data, mime: mime) }
        loadThemePreferences()
        loadZenPreferences()
        if ud.object(forKey: "showOutline") != nil { showOutline = ud.bool(forKey: "showOutline") }
        if let p = ud.string(forKey: "toolPolicy").flatMap(AgentToolPolicy.init(rawValue:)) { toolPolicy = p }
        let savedZoom = ud.double(forKey: "zoom")
        setZoom(savedZoom > 0 ? savedZoom : 1.0)

        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: ud, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reloadProviderSettings()
                self?.reloadFontPreferences()
                self?.loadThemePreferences()
                self?.loadZenPreferences()
            }
        }
        projectFolderObserver = NotificationCenter.default.addObserver(
            forName: ProjectFolderStore.didChangeNotification, object: projectFolderStore, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.projectFolderRevision += 1
            }
        }

        if restoreLastDocument, let last = defaults.url(forKey: "lastDocument"), FileManager.default.fileExists(atPath: last.path) {
            open(last)
        }
        themeObserver = ThemeStore.shared.$themes.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.applyThemeToEditor() }
        }
        startWatchingCurrentFile()
        resumeCloudPolling()
        refreshCloudContext()
    }

    deinit {
        semanticZoomTask?.cancel()
        fileWatcher?.stop()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let projectFolderObserver { NotificationCenter.default.removeObserver(projectFolderObserver) }
    }

    // MARK: - zoom

    private static let zoomSteps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    func zoomIn() { setZoom(Self.zoomSteps.first { $0 > zoom + 0.001 } ?? zoom) }
    func zoomOut() { setZoom(Self.zoomSteps.last { $0 < zoom - 0.001 } ?? zoom) }
    func resetZoom() { setZoom(1.0) }

    private func setZoom(_ z: Double) {
        zoom = min(max(z, 0.5), 3.0)
        editor.webView.pageZoom = zoom
        defaults.set(zoom, forKey: "zoom")
    }

}
