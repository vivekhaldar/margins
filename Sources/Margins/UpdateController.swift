import AppKit
import Foundation
import MarginsCore
import SwiftUI

extension Notification.Name {
    static let marginsInterruptibleAgentsChanged = Notification.Name("marginsInterruptibleAgentsChanged")
}

/// App-level coordinator for periodic GitHub release checks, user-approved downloads,
/// agent-aware restart deferral, and atomic in-place bundle replacement.
@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()

    private static let autoChecksKey = "updaterAutomaticChecksEnabled"
    private static let etagKey = "updaterETag"
    private static let etagContextKey = "updaterETagContext"
    private static let lastCheckedKey = "updaterLastCheckedAt"
    private static let skippedVersionKey = "updaterSkippedVersion"
    private static let rateLimitedUntilKey = "updaterRateLimitedUntil"
    private static let cachedReleaseKey = "updaterCachedRelease"

    @Published var phase: UpdatePhase = .idle
    @Published var automaticChecksEnabled: Bool {
        didSet {
            guard automaticChecksEnabled != oldValue else { return }
            defaults.set(automaticChecksEnabled, forKey: Self.autoChecksKey)
            if automaticChecksEnabled {
                schedulePeriodicChecks()
            } else {
                periodicTask?.cancel()
                periodicTask = nil
            }
        }
    }
    @Published private(set) var lastCheckedAt: Date?
    @Published var lastManualCheckStatus: String?

    let client: GitHubReleaseClient
    let defaults: UserDefaults
    let bundleURL: URL
    let currentVersion: SemanticVersion

    var installTask: Task<Void, Never>?
    var activeInstallID: UUID?
    var graceTimerTask: Task<Void, Never>?
    var periodicTask: Task<Void, Never>?
    private var launchCheckTask: Task<Void, Never>?
    private var agentObserver: NSObjectProtocol?
    private var started = false
    private var isTerminating = false

    var installEligibility: UpdateInstallEligibility {
        UpdateEligibility.evaluateInstallEligibility(bundleURL: bundleURL)
    }

    init(
        client: GitHubReleaseClient = GitHubReleaseClient(),
        defaults: UserDefaults = .standard,
        bundleURL: URL = Bundle.main.bundleURL,
        currentVersion: SemanticVersion? = nil
    ) {
        self.client = client
        self.defaults = defaults
        self.bundleURL = bundleURL
        if let currentVersion {
            self.currentVersion = currentVersion
        } else {
            let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            self.currentVersion = SemanticVersion(parsing: short) ?? SemanticVersion(major: 0, minor: 0, patch: 0)
        }
        if defaults.object(forKey: Self.autoChecksKey) == nil {
            self.automaticChecksEnabled = true
        } else {
            self.automaticChecksEnabled = defaults.bool(forKey: Self.autoChecksKey)
        }
        if let timestamp = defaults.object(forKey: Self.lastCheckedKey) as? Double {
            self.lastCheckedAt = Date(timeIntervalSince1970: timestamp)
        }
    }

    deinit {
        launchCheckTask?.cancel()
        periodicTask?.cancel()
        installTask?.cancel()
        graceTimerTask?.cancel()
        if let agentObserver { NotificationCenter.default.removeObserver(agentObserver) }
    }

    func start() {
        guard !started else { return }
        started = true
        surfacePendingSwapErrorIfAny()
        cleanupStaleUpdateCaches()
        agentObserver = NotificationCenter.default.addObserver(
            forName: .marginsInterruptibleAgentsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleInterruptibleAgentCountChanged()
            }
        }
        guard automaticChecksEnabled else { return }
        launchCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, self.automaticChecksEnabled else { return }
            await self.checkForUpdates(userInitiated: false)
        }
        schedulePeriodicChecks()
    }

    func handleSystemWake() {
        guard automaticChecksEnabled,
              UpdateEligibility.shouldCheckOnWake(lastCheckedAt: lastCheckedAt) else { return }
        Task { await checkForUpdates(userInitiated: false) }
    }

    /// Cancels any pending deferred update if the user explicitly quits Margins.
    func handleManualQuit() {
        isTerminating = true
        if case .restarting = phase { return }
        activeInstallID = nil
        graceTimerTask?.cancel()
        graceTimerTask = nil
        installTask?.cancel()
        installTask = nil
        phase = UpdateEligibility.handleCancel(phase: phase, eligibility: installEligibility)
    }

    private func schedulePeriodicChecks() {
        periodicTask?.cancel()
        periodicTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(UpdateEligibility.checkInterval))
                guard !Task.isCancelled, let self, self.automaticChecksEnabled else { return }
                await self.checkForUpdates(userInitiated: false)
            }
        }
    }

    private var etagContext: String {
        "\(currentVersion)-\(SemanticVersion.currentMacOSVersion())"
    }

    private var savedETag: String? {
        guard defaults.string(forKey: Self.etagContextKey) == etagContext else { return nil }
        return defaults.string(forKey: Self.etagKey)
    }

    private func saveETag(_ etag: String?) {
        if let etag {
            defaults.set(etag, forKey: Self.etagKey)
            defaults.set(etagContext, forKey: Self.etagContextKey)
        }
    }

    private var skippedVersion: SemanticVersion? {
        defaults.string(forKey: Self.skippedVersionKey).flatMap(SemanticVersion.init(parsing:))
    }

    private var rateLimitedUntil: Date? {
        guard let ts = defaults.object(forKey: Self.rateLimitedUntilKey) as? Double else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    private func loadCachedRelease() -> UpdateRelease? {
        guard let data = defaults.data(forKey: Self.cachedReleaseKey) else { return nil }
        return try? JSONDecoder().decode(UpdateRelease.self, from: data)
    }

    private func saveCachedRelease(_ release: UpdateRelease?) {
        if let release, let data = try? JSONEncoder().encode(release) {
            defaults.set(data, forKey: Self.cachedReleaseKey)
        } else {
            defaults.removeObject(forKey: Self.cachedReleaseKey)
        }
    }

    func isBusyInstalling() -> Bool {
        switch phase {
        case .downloading, .verifying, .staging, .waitingForAgents, .restarting:
            return true
        case .idle, .checking, .available, .error:
            return false
        }
    }

    func checkForUpdatesFromMenu() {
        Task {
            await checkForUpdates(userInitiated: true)
            presentMenuCheckResult()
        }
    }

    func checkForUpdates(userInitiated: Bool) async {
        guard !isBusyInstalling() else { return }
        if !userInitiated {
            guard automaticChecksEnabled,
                  UpdateEligibility.canPerformAutomaticCheck(rateLimitedUntil: rateLimitedUntil) else { return }
        }
        let previousPhase = phase
        if userInitiated {
            phase = .checking
            lastManualCheckStatus = "Checking for updates…"
        }
        let etag = userInitiated ? nil : savedETag
        let skipped = userInitiated ? nil : skippedVersion
        do {
            let (result, newETag) = try await client.fetchLatestRelease(
                etag: etag,
                currentVersion: currentVersion,
                skippedVersion: skipped
            )
            guard !isBusyInstalling() else { return }
            if let newETag { saveETag(newETag) }
            applyCheckResult(result, previousRelease: previousPhase.release, userInitiated: userInitiated)
        } catch {
            guard !isBusyInstalling() else { return }
            if userInitiated {
                let msg = error.localizedDescription
                lastManualCheckStatus = msg
                phase = .error(release: previousPhase.release, message: msg)
            } else {
                phase = previousPhase
            }
        }
    }

    private func applyCheckResult(
        _ result: ReleaseCheckResult,
        previousRelease: UpdateRelease?,
        userInitiated: Bool
    ) {
        let now = Date()
        switch result {
        case .updateAvailable(let release):
            recordCheckTime(now)
            defaults.removeObject(forKey: Self.rateLimitedUntilKey)
            saveCachedRelease(release)
            phase = .available(release, eligible: installEligibility)
            if userInitiated { lastManualCheckStatus = "Margins \(release.version) is available." }
        case .notModified:
            recordCheckTime(now)
            if let cached = loadCachedRelease(), cached.version > currentVersion, cached.version != skippedVersion {
                phase = .available(cached, eligible: installEligibility)
            } else if case .checking = phase {
                phase = .idle
            }
            if userInitiated { lastManualCheckStatus = "Margins \(currentVersion) is up to date." }
        case .upToDate:
            recordCheckTime(now)
            defaults.removeObject(forKey: Self.rateLimitedUntilKey)
            saveCachedRelease(nil)
            phase = .idle
            if userInitiated { lastManualCheckStatus = "Margins \(currentVersion) is up to date." }
        case .rateLimited(let retryAfter):
            defaults.set(retryAfter.timeIntervalSince1970, forKey: Self.rateLimitedUntilKey)
            if userInitiated {
                lastManualCheckStatus = "GitHub API rate limit reached. Try again later."
                phase = .error(release: previousRelease, message: "GitHub API rate limit reached. Try again later.")
            }
        }
    }

    private func presentMenuCheckResult() {
        switch phase {
        case .idle:
            let alert = NSAlert()
            alert.messageText = "You’re up to date"
            alert.informativeText = "Margins \(currentVersion) is currently the newest version available."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        case .available(let release, let eligible):
            let alert = NSAlert()
            alert.messageText = "Margins \(release.version) is available"
            let summary = UpdateEligibility.summarizeReleaseNotes(release.notes)
            alert.informativeText = summary.isEmpty
                ? "Current version: \(currentVersion)."
                : "Current version: \(currentVersion)\n\n\(summary)"
            if eligible.isEligible {
                alert.addButton(withTitle: "Update & Restart")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { startUpdate(release) }
            } else {
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { openReleasePage(release) }
            }
        case .error(let release, let message):
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t Check for Updates"
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            if let release {
                alert.addButton(withTitle: "Open Release Page")
                if alert.runModal() == .alertSecondButtonReturn { openReleasePage(release) }
            } else {
                alert.runModal()
            }
        default:
            break
        }
    }

    private func recordCheckTime(_ date: Date) {
        lastCheckedAt = date
        defaults.set(date.timeIntervalSince1970, forKey: Self.lastCheckedKey)
    }

    func dismissForNow() {
        guard case .available = phase else { return }
        phase = .idle
    }

    func skipVersion(_ version: SemanticVersion) {
        defaults.set(version.description, forKey: Self.skippedVersionKey)
        saveCachedRelease(nil)
        phase = .idle
    }

    func openReleasePage(_ release: UpdateRelease) {
        NSWorkspace.shared.open(release.htmlURL)
    }

    func cancelUpdate() {
        activeInstallID = nil
        installTask?.cancel()
        installTask = nil
        graceTimerTask?.cancel()
        graceTimerTask = nil
        phase = UpdateEligibility.handleCancel(phase: phase, eligibility: installEligibility)
    }

    func handleInterruptibleAgentCountChanged() {
        guard !isTerminating else { return }
        let count = DocumentWindows.shared.activeInterruptibleAgentCount
        let transition = UpdateEligibility.handleAgentCountChange(phase: phase, activeAgents: count)
        phase = transition.phase
        if transition.shouldCancelGraceTimer {
            graceTimerTask?.cancel()
            graceTimerTask = nil
        }
        if transition.shouldScheduleGraceTimer, graceTimerTask == nil {
            scheduleRestartAfterGrace()
        }
    }

    private func scheduleRestartAfterGrace() {
        graceTimerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(UpdateEligibility.restartGracePeriod))
            guard !Task.isCancelled, let self, !self.isTerminating else { return }
            self.graceTimerTask = nil
            let count = DocumentWindows.shared.activeInterruptibleAgentCount
            let stagedURL: URL? = if case .waitingForAgents(_, let url, _) = self.phase { url } else { nil }
            let transition = UpdateEligibility.handleGracePeriodElapsed(phase: self.phase, activeAgents: count)
            self.phase = transition.phase
            if transition.shouldExecuteSwap, let release = transition.phase.release, let stagedURL {
                self.finishSwapAndTerminate(release: release, stagedAppURL: stagedURL)
            }
        }
    }
}
