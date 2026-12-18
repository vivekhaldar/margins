import Combine
import Foundation
import MarginsCore
import SwiftUI

/// A tool call waiting for the author's go-ahead, shown on its instruction card.
public struct PermissionAsk: Identifiable {
    public let request: PermissionRequest
    public let step: Int
    public let resume: (PermissionDecision) -> Void
    public var id: String { request.id }

    public init(request: PermissionRequest, step: Int, resume: @escaping (PermissionDecision) -> Void) {
        self.request = request
        self.step = step
        self.resume = resume
    }
}

public struct PendingInfo: Equatable {
    public var total = 0
    public var byStep: [Int: Int] = [:]
    public var selected = 0

    public init(total: Int = 0, byStep: [Int: Int] = [:], selected: Int = 0) {
        self.total = total
        self.byStep = byStep
        self.selected = selected
    }
}

@MainActor
public final class AppState: ObservableObject {
    @Published public var doc = MarginsDocument() {
        didSet {
            scheduleThreads()
            if doc.html != oldValue.html { scheduleSemanticZoomWordCountRefresh() }
        }
    }
    @Published public var fileURL: URL
    @Published public var pending = PendingInfo() { didSet { scheduleThreads() } }
    @Published public var inFlight = 0 { didSet { if inFlight != oldValue { notifyInterruptibleAgentsChanged() } } }
    @Published public var previewing: Version?
    @Published public var showHistory = false
    @Published public var showOutline = true {
        didSet {
            defaults.set(showOutline, forKey: "showOutline")
            let on = showOutline
            Task { await editor.setOutline(on) }
        }
    }
    @Published public var hoveredStep: Int?
    /// A provenance inspector can reveal the exact instruction that produced a range.
    @Published public var revealedIntentID: UUID?
    @Published public var instructionRevealRequest = UUID()
    /// What the backend agent may do (web, commands, files). Persisted.
    @Published public var toolPolicy: AgentToolPolicy = .research {
        didSet { defaults.set(toolPolicy.rawValue, forKey: "toolPolicy") }
    }
    /// Latest reasoning/narration per working instruction (not persisted).
    @Published public var liveThought: [Int: String] = [:] { didSet { scheduleThreads() } }
    /// Tool calls awaiting approval, per instruction step.
    @Published public var permissionAsks: [Int: PermissionAsk] = [:] { didSet { scheduleThreads() } }
    public var threadsPush: Task<Void, Never>?
    public var lastThreadsJSON = ""
    public var lastWorkingRunsJSON = ""
    public var running: [Int: Task<Void, Never>] = [:] { didSet { if running.count != oldValue.count { notifyInterruptibleAgentsChanged() } } }
    public var documentSessionID = UUID()
    public var activeRunIDs: [Int: UUID] = [:]
    public var lastRunsJSON = ""
    /// Steps whose next thought starts a fresh paragraph (a tool call happened since the last one).
    public var thoughtBreak: Set<Int> = []
    @Published public var lastError: String?
    @Published public var semanticZoomStop: SemanticZoomStop = .full
    @Published public var semanticZoomLoading = false {
        didSet { if semanticZoomLoading != oldValue { notifyInterruptibleAgentsChanged() } }
    }
    @Published public var semanticZoomError: String?
    @Published public var semanticZoomWordCount = 0
    @Published public var semanticZoomSourceWordCount = 0
    @Published public var semanticZoomStartedAt: Date?
    @Published public var semanticZoomStatus: String?
    @Published public var semanticZoomHTML: String?
    public var semanticZoomTask: Task<Void, Never>?
    public var semanticZoomWordCountTask: Task<Void, Never>?
    public var semanticZoomRequestID = UUID()
    public var semanticZoomAnchorHeading: String?
    public var semanticZoomCache = SemanticZoomCache()

    @Published public var providers: [ProviderConfig] { didSet { persistProviders(); reconcileAgentTarget() } }
    @Published public var agentTarget: AgentTarget { didSet { agentTargetChanged(from: oldValue) } }
    public var lastLocalProviderID: UUID {
        didSet { if lastLocalProviderID != oldValue { defaults.set(lastLocalProviderID.uuidString, forKey: "activeProvider") } }
    }
    public var lastCloudBackend: CloudBackend {
        didSet { if lastCloudBackend != oldValue { defaults.set(lastCloudBackend.rawValue, forKey: "lastCloudBackend") } }
    }
    @Published public var enabledCloudBackends: Set<CloudBackend> {
        didSet {
            guard enabledCloudBackends != oldValue else { return }
            defaults.set(CloudBackend.allCases.filter(enabledCloudBackends.contains).map(\.rawValue), forKey: "enabledCloudBackends")
            reconcileAgentTarget()
        }
    }
    @Published public var models: [UUID: [ModelInfo]] = [:]
    @Published public private(set) var zoom: Double = 1.0
    @Published public var fontPreferences: FontPreferences {
        didSet {
            guard fontPreferences != oldValue else { return }
            persistFontPreferences()
            applyFontsToEditor()
        }
    }
    // Theme state (logic in AppState+Theme.swift)
    @Published public var selectedThemeID = MarginsTheme.defaultID {
        didSet {
            guard selectedThemeID != oldValue else { return }
            defaults.set(selectedThemeID, forKey: "selectedThemeID")
            applyThemeToEditor()
        }
    }
    @Published public var appearanceMode = AppearanceMode.system {
        didSet {
            guard appearanceMode != oldValue else { return }
            defaults.set(appearanceMode.rawValue, forKey: "appearanceMode")
            applyAppearance()
        }
    }
    /// The window's effective appearance (system or forced), reported by ContentView.
    @Published public var effectiveColorScheme = ThemeColorScheme.light {
        didSet { if effectiveColorScheme != oldValue { applyThemeToEditor() } }
    }
    public var themeObserver: AnyCancellable?
    // Zen Mode state (logic in AppState+Zen.swift); zenMode is per window, the options persist.
    @Published public var zenMode = false { didSet { if zenMode != oldValue { zenModeChanged() } } }
    @Published public var zenTypewriter = false { didSet { persistZenPreferences(changed: zenTypewriter != oldValue) } }
    @Published public var zenParagraphFocus = false { didSet { persistZenPreferences(changed: zenParagraphFocus != oldValue) } }
    public var zenRestoreHistory = false
    /// Unsent instruction text; lives here so it survives the instruction pane being hidden (Zen Mode).
    @Published public var composerDraft = ""

    public let editor = EditorBridge()
    public var instances: [UUID: (config: ProviderConfig, provider: ModelProvider)] = [:]
    public let defaults: UserDefaults
    public var saveTask: Task<Void, Never>?
    public let saveIOQueue = DispatchQueue(label: "com.vivekhaldar.margins.save", qos: .utility)
    public var saveWriteGeneration = 0
    public var reloadGuard = ExternalReloadGuard() {
        didSet {
            if pendingExternalChangeURL != reloadGuard.pendingExternalURL {
                pendingExternalChangeURL = reloadGuard.pendingExternalURL
            }
        }
    }
    public var hasUnsavedLocalEdits: Bool { reloadGuard.hasUnsavedLocalEdits() }
    @Published public private(set) var pendingExternalChangeURL: URL?
    @Published public var externalConflictHunks: [ConflictHunk] = []
    private var settingsObserver: NSObjectProtocol?
    private var projectFolderObserver: NSObjectProtocol?
    public let projectFolderStore: ProjectFolderStore
    public var fileWatcher: FileChangeWatcher?
    @Published public var projectFolderRevision = 0

    // Cloud agent state: Copilot (logic in AppState+CloudAgents.swift)
    @Published public var cloudRepo = ""
    @Published public var cloudBaseRef = "main"
    /// Settings › Copilot Cloud › Pull requests. Defaults to `.auto` even when the legacy
    /// "cloudDefaultCreatePR" switch was on: Auto still opens a PR for code-change instructions.
    @Published public var cloudPRPolicy: CloudPRPolicy {
        didSet {
            guard cloudPRPolicy != oldValue else { return }
            defaults.set(cloudPRPolicy.rawValue, forKey: "cloudPRPolicy")
        }
    }
    /// Copilot Cloud model ID for the next launch; empty = GitHub's server-side default.
    @Published public var cloudModel = ""
    @Published public var cloudDefaultModel: String {
        didSet {
            guard cloudDefaultModel != oldValue else { return }
            defaults.set(cloudDefaultModel, forKey: "cloudDefaultModel")
            if cloudModel == oldValue { cloudModel = cloudDefaultModel }
        }
    }
    @Published public var cloudAuthStatus: CopilotCloudAuthStatus?
    @Published public var cloudDirtyFilesCount = 0
    @Published public var cloudLogs: [UUID: String] = [:]
    @Published public var cloudStreamingIntentIDs: Set<UUID> = []
    public var cloudPollTasks: [UUID: Task<Void, Never>] = [:]
    public var cloudLogTasks: [UUID: Task<Void, Never>] = [:]
    public var cloudNotifiedAttention: Set<UUID> = []
    public let cloudClient = CopilotCloudClient()
    // Amp Cloud state (logic in AppState+AmpCloud.swift); `cloudRepo` doubles as the Amp project.
    @Published public var ampDetached = false
    @Published public var ampDefaultDetached: Bool {
        didSet {
            guard ampDefaultDetached != oldValue else { return }
            defaults.set(ampDefaultDetached, forKey: "ampDefaultDetached")
            if ampDetached == oldValue { ampDetached = ampDefaultDetached }
        }
    }
    @Published public var ampAuthStatus: AmpPreflightStatus?
    public var ampStreamTasks: [UUID: Task<Void, Never>] = [:] {
        didSet { if ampStreamTasks.count != oldValue.count { notifyInterruptibleAgentsChanged() } }
    }
    /// Local runs, live Amp streams, and semantic zoom generation that must finish before an update restart.
    public var interruptibleAgentCount: Int {
        max(inFlight, running.count) + ampStreamTasks.count + (semanticZoomLoading ? 1 : 0)
    }

    private func notifyInterruptibleAgentsChanged() {
        NotificationCenter.default.post(name: .marginsInterruptibleAgentsChanged, object: self)
    }
    public let ampSerializer = AmpTurnSerializer()
    /// Shared by every window so the key is read from `pass` (and pinentry shown) at most once per launch.
    public static let sharedAmpClient = AmpCloudClient()

    public init(restoreLastDocument: Bool = false, untitledURL: URL? = nil, defaults: UserDefaults = .standard,
                projectFolderStore: ProjectFolderStore = .shared) {
        self.defaults = defaults
        self.projectFolderStore = projectFolderStore
        let ud = defaults
        // Live apps always run; the per-document trust list from early builds is stale.
        ud.removeObject(forKey: "liveAppTrustedDocuments")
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
        semanticZoomWordCountTask?.cancel()
        fileWatcher?.stop()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let projectFolderObserver { NotificationCenter.default.removeObserver(projectFolderObserver) }
    }

    // MARK: - zoom

    private static let zoomSteps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    public func zoomIn() { setZoom(Self.zoomSteps.first { $0 > zoom + 0.001 } ?? zoom) }
    public func zoomOut() { setZoom(Self.zoomSteps.last { $0 < zoom - 0.001 } ?? zoom) }
    public func resetZoom() { setZoom(1.0) }

    private func setZoom(_ z: Double) {
        zoom = min(max(z, 0.5), 3.0)
        editor.webView.pageZoom = zoom
        defaults.set(zoom, forKey: "zoom")
    }

}

public extension Notification.Name {
    static let marginsInterruptibleAgentsChanged = Notification.Name("marginsInterruptibleAgentsChanged")
}
