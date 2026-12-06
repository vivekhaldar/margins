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
    var graceTimerTask: Task<Void, Never>?
    var periodicTask: Task<Void, Never>?
    private var launchCheckTask: Task<Void, Never>?
    private var agentObserver: NSObjectProtocol?
    private var started = false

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
        if case .restarting = phase { return }
        graceTimerTask?.cancel()
        graceTimerTask = nil
        installTask?.cancel()
        installTask = nil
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
        let etag = userInitiated ? nil : defaults.string(forKey: Self.etagKey)
        let skipped = userInitiated ? nil : skippedVersion
        do {
            let (result, newETag) = try await client.fetchLatestRelease(
                etag: etag,
                currentVersion: currentVersion,
                skippedVersion: skipped
            )
            if let newETag { defaults.set(newETag, forKey: Self.etagKey) }
            applyCheckResult(result, userInitiated: userInitiated)
        } catch {
            if userInitiated {
                let msg = error.localizedDescription
                lastManualCheckStatus = msg
                phase = .error(release: previousPhase.release, message: msg)
            } else {
                phase = previousPhase
            }
        }
    }

    private func applyCheckResult(_ result: ReleaseCheckResult, userInitiated: Bool) {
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
                phase = .error(release: nil, message: "GitHub API rate limit reached. Try again later.")
            }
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
        installTask?.cancel()
        installTask = nil
        graceTimerTask?.cancel()
        graceTimerTask = nil
        phase = UpdateEligibility.handleCancel(phase: phase, eligibility: installEligibility)
    }

    func handleInterruptibleAgentCountChanged() {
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
            guard !Task.isCancelled, let self else { return }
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
