import Foundation

public enum UpdateIneligibilityReason: Equatable, Sendable {
    case notAnAppBundle
    case mountedDiskImage
    case appTranslocation
    case readOnlyLocation

    public var userMessage: String {
        switch self {
        case .notAnAppBundle:
            return "In-place updates are only available when running Margins.app."
        case .mountedDiskImage:
            return "Move Margins.app out of the disk image into Applications to enable in-place updates."
        case .appTranslocation:
            return "Move Margins.app to Applications and reopen it to enable in-place updates."
        case .readOnlyLocation:
            return "Margins.app is in a read-only folder. Download the update from GitHub instead."
        }
    }
}

public enum UpdateInstallEligibility: Equatable, Sendable {
    case eligible(appBundleURL: URL)
    case ineligible(reason: UpdateIneligibilityReason)

    public var isEligible: Bool {
        if case .eligible = self { return true }
        return false
    }
}

public enum UpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case available(UpdateRelease, eligible: UpdateInstallEligibility)
    case downloading(release: UpdateRelease, progress: Double, stage: String)
    case verifying(release: UpdateRelease, stage: String)
    case staging(release: UpdateRelease)
    case waitingForAgents(release: UpdateRelease, stagedAppURL: URL, activeAgents: Int)
    case restarting(release: UpdateRelease)
    case error(release: UpdateRelease?, message: String)

    public var release: UpdateRelease? {
        switch self {
        case .idle, .checking:
            return nil
        case .available(let release, _),
             .downloading(let release, _, _),
             .verifying(let release, _),
             .staging(let release),
             .waitingForAgents(let release, _, _),
             .restarting(let release):
            return release
        case .error(let release, _):
            return release
        }
    }

    public var isToolbarVisible: Bool {
        switch self {
        case .idle, .checking:
            return false
        case .available, .downloading, .verifying, .staging, .waitingForAgents, .restarting, .error:
            return true
        }
    }
}

/// Pure eligibility checks, scheduling guards, and deferred-restart state transitions.
public enum UpdateEligibility {
    public static let expectedBundleIdentifier = "com.vivekhaldar.margins"
    public static let checkInterval: TimeInterval = 4 * 3600
    public static let wakeDebounceInterval: TimeInterval = 3600
    public static let restartGracePeriod: TimeInterval = 2.0

    public static func evaluateInstallEligibility(
        bundleURL: URL,
        isDirectory: Bool,
        isParentWritable: Bool
    ) -> UpdateInstallEligibility {
        let standardized = bundleURL.standardizedFileURL
        let path = standardized.path
        guard isDirectory, standardized.pathExtension.lowercased() == "app" else {
            return .ineligible(reason: .notAnAppBundle)
        }
        if path.contains("/AppTranslocation/") {
            return .ineligible(reason: .appTranslocation)
        }
        if path.hasPrefix("/Volumes/") {
            return .ineligible(reason: .mountedDiskImage)
        }
        guard isParentWritable else {
            return .ineligible(reason: .readOnlyLocation)
        }
        return .eligible(appBundleURL: standardized)
    }

    public static func evaluateInstallEligibility(
        bundleURL: URL,
        fileManager: FileManager = .default
    ) -> UpdateInstallEligibility {
        let standardized = bundleURL.standardizedFileURL
        var isDir: ObjCBool = false
        let exists = fileManager.fileExists(atPath: standardized.path, isDirectory: &isDir)
        let parentPath = standardized.deletingLastPathComponent().path
        let writable = fileManager.isWritableFile(atPath: parentPath)
        return evaluateInstallEligibility(
            bundleURL: standardized,
            isDirectory: exists && isDir.boolValue,
            isParentWritable: writable
        )
    }

    public static func shouldCheckOnWake(
        lastCheckedAt: Date?,
        now: Date = Date(),
        minimumInterval: TimeInterval = wakeDebounceInterval
    ) -> Bool {
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= minimumInterval
    }

    public static func canPerformAutomaticCheck(rateLimitedUntil: Date?, now: Date = Date()) -> Bool {
        guard let rateLimitedUntil else { return true }
        return now >= rateLimitedUntil
    }

    public static func phaseAfterStaging(
        release: UpdateRelease,
        stagedAppURL: URL,
        activeAgents: Int
    ) -> UpdatePhase {
        if activeAgents > 0 {
            return .waitingForAgents(release: release, stagedAppURL: stagedAppURL, activeAgents: activeAgents)
        }
        return .restarting(release: release)
    }

    public struct AgentChangeTransition: Equatable, Sendable {
        public let phase: UpdatePhase
        public let shouldScheduleGraceTimer: Bool
        public let shouldCancelGraceTimer: Bool
    }

    public static func handleAgentCountChange(
        phase: UpdatePhase,
        activeAgents: Int
    ) -> AgentChangeTransition {
        guard case .waitingForAgents(let release, let stagedAppURL, _) = phase else {
            return AgentChangeTransition(phase: phase, shouldScheduleGraceTimer: false, shouldCancelGraceTimer: false)
        }
        let clamped = max(0, activeAgents)
        let next = UpdatePhase.waitingForAgents(release: release, stagedAppURL: stagedAppURL, activeAgents: clamped)
        if clamped == 0 {
            return AgentChangeTransition(phase: next, shouldScheduleGraceTimer: true, shouldCancelGraceTimer: false)
        }
        return AgentChangeTransition(phase: next, shouldScheduleGraceTimer: false, shouldCancelGraceTimer: true)
    }

    public struct GraceElapsedTransition: Equatable, Sendable {
        public let phase: UpdatePhase
        public let shouldExecuteSwap: Bool
    }

    public static func handleGracePeriodElapsed(
        phase: UpdatePhase,
        activeAgents: Int
    ) -> GraceElapsedTransition {
        guard case .waitingForAgents(let release, let stagedAppURL, _) = phase else {
            return GraceElapsedTransition(phase: phase, shouldExecuteSwap: false)
        }
        if activeAgents == 0 {
            return GraceElapsedTransition(phase: .restarting(release: release), shouldExecuteSwap: true)
        }
        return GraceElapsedTransition(
            phase: .waitingForAgents(release: release, stagedAppURL: stagedAppURL, activeAgents: activeAgents),
            shouldExecuteSwap: false
        )
    }

    public static func handleCancel(
        phase: UpdatePhase,
        eligibility: UpdateInstallEligibility
    ) -> UpdatePhase {
        switch phase {
        case .downloading(let release, _, _),
             .verifying(let release, _),
             .staging(let release),
             .waitingForAgents(let release, _, _):
            return .available(release, eligible: eligibility)
        default:
            return phase
        }
    }

    /// Generates a short bullet/prose summary from GitHub release notes for the popover.
    public static func summarizeReleaseNotes(_ markdown: String, maxLines: Int = 5) -> String {
        let lines = markdown
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var kept: [String] = []
        for line in lines {
            if line.hasPrefix("## Install") || line.hasPrefix("## Verification") || line.hasPrefix("## Source") {
                break
            }
            if line.hasPrefix("#") && kept.isEmpty { continue }
            kept.append(line)
            if kept.count >= maxLines { break }
        }
        return kept.joined(separator: "\n")
    }
}
