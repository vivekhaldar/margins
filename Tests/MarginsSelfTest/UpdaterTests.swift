import Foundation
@testable import MarginsCore

func runUpdaterTests() {
    test("SemanticVersion parsing and comparison") {
        check(SemanticVersion(parsing: "0.8.0") == SemanticVersion(major: 0, minor: 8, patch: 0), "plain semver")
        check(SemanticVersion(parsing: "release_0.8.0") == SemanticVersion(major: 0, minor: 8, patch: 0), "release_ prefix")
        check(SemanticVersion(parsing: "release_v0.9.0") == SemanticVersion(major: 0, minor: 9, patch: 0), "release_v prefix")
        check(SemanticVersion(parsing: "v1.2.3") == SemanticVersion(major: 1, minor: 2, patch: 3), "v prefix")
        check(SemanticVersion(parsing: "14.0") == SemanticVersion(major: 14, minor: 0, patch: 0), "2-component macOS version")
        check(SemanticVersion(parsing: "release_0.9.0-beta.1") == nil, "reject prerelease suffix")
        check(SemanticVersion(parsing: "") == nil, "reject empty")
        check(SemanticVersion(parsing: "abc") == nil, "reject non-numeric")

        let v080 = SemanticVersion(major: 0, minor: 8, patch: 0)
        let v090 = SemanticVersion(major: 0, minor: 9, patch: 0)
        let v100 = SemanticVersion(major: 1, minor: 0, patch: 0)
        check(v080 < v090, "minor comparison")
        check(v090 < v100, "major comparison")
        check(!(v090 < v090), "equal not less")
    }

    test("GitHubReleaseClient selection and filtering") {
        let baseURL = URL(string: "https://github.com/vivekhaldar/margins/releases/tag/release_0.9.0")!
        let dmgArm = ReleaseAsset(
            name: "Margins-0.9.0-arm64.dmg",
            browserDownloadURL: URL(string: "https://example.com/Margins-0.9.0-arm64.dmg")!,
            size: 12_000_000
        )
        let sourceAsset = ReleaseAsset(
            name: "RELEASE-SOURCE.json",
            browserDownloadURL: URL(string: "https://example.com/RELEASE-SOURCE.json")!,
            size: 600
        )
        let sumsAsset = ReleaseAsset(
            name: "SHA256SUMS.txt",
            browserDownloadURL: URL(string: "https://example.com/SHA256SUMS.txt")!,
            size: 256
        )
        let payload = GitHubReleasePayload(
            tagName: "release_0.9.0",
            name: "Margins 0.9.0",
            body: "## What's Changed\n- Auto-updates\n## Install\nDrag to Applications",
            htmlURL: baseURL,
            draft: false,
            prerelease: false,
            publishedAt: "2026-05-01T12:00:00Z",
            assets: [dmgArm, sourceAsset, sumsAsset]
        )

        let v080 = SemanticVersion(major: 0, minor: 8, patch: 0)
        let v090 = SemanticVersion(major: 0, minor: 9, patch: 0)
        let selected = GitHubReleaseClient.selectRelease(from: payload, currentVersion: v080, architecture: "arm64")
        check(selected != nil, "selects newer arm64 release")
        check(selected?.version == v090, "parsed version matches")
        check(selected?.releaseSourceAsset?.name == "RELEASE-SOURCE.json", "captures RELEASE-SOURCE.json")
        check(selected?.checksumsAsset?.name == "SHA256SUMS.txt", "captures SHA256SUMS.txt")

        check(GitHubReleaseClient.selectRelease(from: payload, currentVersion: v090, architecture: "arm64") == nil, "ignores equal version")
        check(GitHubReleaseClient.selectRelease(from: payload, currentVersion: v080, architecture: "x86_64") == nil, "ignores missing arch")
        check(
            GitHubReleaseClient.selectRelease(from: payload, currentVersion: v080, architecture: "arm64", skippedVersion: v090) == nil,
            "ignores skipped version"
        )

        let draft = GitHubReleasePayload(tagName: "release_0.9.0", htmlURL: baseURL, draft: true, prerelease: false, assets: [dmgArm])
        let pre = GitHubReleasePayload(tagName: "release_0.9.0", htmlURL: baseURL, draft: false, prerelease: true, assets: [dmgArm])
        check(GitHubReleaseClient.selectRelease(from: draft, currentVersion: v080, architecture: "arm64") == nil, "ignores draft")
        check(GitHubReleaseClient.selectRelease(from: pre, currentVersion: v080, architecture: "arm64") == nil, "ignores prerelease")
    }

    test("SHA256SUMS, RELEASE-SOURCE.json, and minimumMacOS verification") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-updater-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("Margins-0.9.0-arm64.dmg")
        let content = Data("fake dmg bytes".utf8)
        try content.write(to: fileURL)
        let digest = GitHubReleaseClient.sha256Hex(of: content)
        check(try GitHubReleaseClient.sha256Hex(ofFile: fileURL) == digest, "file sha256 matches data sha256")

        let sums = """
        \(digest)  Margins-0.9.0-arm64.dmg
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef *README.md
        """
        let parsed = GitHubReleaseClient.parseSHA256Sums(sums)
        check(parsed["Margins-0.9.0-arm64.dmg"] == digest, "parses standard sha256sum line")
        check(parsed["README.md"]?.count == 64, "parses binary-mode star prefix")

        let meta = ReleaseSourceMetadata(
            version: "0.9.0",
            minimumMacOS: "14.0",
            executableSHA256: digest,
            artifacts: ["Margins-0.9.0-arm64.dmg": digest]
        )
        try GitHubReleaseClient.verifyArtifactSHA256(
            fileURL: fileURL,
            filename: "Margins-0.9.0-arm64.dmg",
            releaseSource: meta,
            checksumsText: sums
        )
        check(true, "matching dual checksum passes")

        let badMeta = ReleaseSourceMetadata(
            version: "0.9.0",
            artifacts: ["Margins-0.9.0-arm64.dmg": String(repeating: "0", count: 64)]
        )
        var threwMismatch = false
        do {
            try GitHubReleaseClient.verifyArtifactSHA256(
                fileURL: fileURL,
                filename: "Margins-0.9.0-arm64.dmg",
                releaseSource: badMeta,
                checksumsText: sums
            )
        } catch UpdateClientError.checksumMismatch {
            threwMismatch = true
        }
        check(threwMismatch, "disagreeing checksum throws checksumMismatch")

        var threwMissing = false
        do {
            try GitHubReleaseClient.verifyArtifactSHA256(
                fileURL: fileURL,
                filename: "other.dmg",
                releaseSource: meta,
                checksumsText: sums
            )
        } catch UpdateClientError.missingChecksum {
            threwMissing = true
        }
        check(threwMissing, "missing checksum throws missingChecksum")

        try GitHubReleaseClient.verifyMinimumMacOS(meta, currentOS: SemanticVersion(major: 15, minor: 0, patch: 0))
        var threwIncompatible = false
        do {
            try GitHubReleaseClient.verifyMinimumMacOS(meta, currentOS: SemanticVersion(major: 13, minor: 6, patch: 0))
        } catch UpdateClientError.incompatibleMacOS {
            threwIncompatible = true
        }
        check(threwIncompatible, "older macOS throws incompatibleMacOS")
    }

    test("Install target eligibility") {
        let appURL = URL(fileURLWithPath: "/Applications/Margins.app")
        check(
            UpdateEligibility.evaluateInstallEligibility(bundleURL: appURL, isDirectory: true, isParentWritable: true)
                == .eligible(appBundleURL: appURL),
            "writable .app is eligible"
        )
        check(
            UpdateEligibility.evaluateInstallEligibility(bundleURL: appURL, isDirectory: true, isParentWritable: false)
                == .ineligible(reason: .readOnlyLocation),
            "read-only parent is ineligible"
        )
        let bareBinary = URL(fileURLWithPath: "/Users/dev/margins/.build/debug/Margins")
        check(
            UpdateEligibility.evaluateInstallEligibility(bundleURL: bareBinary, isDirectory: false, isParentWritable: true)
                == .ineligible(reason: .notAnAppBundle),
            "bare binary is ineligible"
        )
        let dmgApp = URL(fileURLWithPath: "/Volumes/Margins 0.8.0/Margins.app")
        check(
            UpdateEligibility.evaluateInstallEligibility(bundleURL: dmgApp, isDirectory: true, isParentWritable: true)
                == .ineligible(reason: .mountedDiskImage),
            "mounted DMG is ineligible"
        )
        let translocated = URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/ABC/d/Margins.app")
        check(
            UpdateEligibility.evaluateInstallEligibility(bundleURL: translocated, isDirectory: true, isParentWritable: true)
                == .ineligible(reason: .appTranslocation),
            "AppTranslocation is ineligible"
        )
    }

    test("Deferred restart state transitions and scheduling guards") {
        let release = UpdateRelease(
            version: SemanticVersion(major: 0, minor: 9, patch: 0),
            tagName: "release_0.9.0",
            title: "Margins 0.9.0",
            notes: "",
            htmlURL: URL(string: "https://github.com/vivekhaldar/margins/releases/tag/release_0.9.0")!,
            dmgAsset: ReleaseAsset(
                name: "Margins-0.9.0-arm64.dmg",
                browserDownloadURL: URL(string: "https://example.com/Margins-0.9.0-arm64.dmg")!,
                size: 100
            )
        )
        let staged = URL(fileURLWithPath: "/tmp/staged/Margins.app")
        let eligibility = UpdateInstallEligibility.eligible(appBundleURL: URL(fileURLWithPath: "/Applications/Margins.app"))

        let immediate = UpdateEligibility.phaseAfterStaging(release: release, stagedAppURL: staged, activeAgents: 0)
        check(immediate == .restarting(release: release), "0 active agents restarts immediately")

        let waiting = UpdateEligibility.phaseAfterStaging(release: release, stagedAppURL: staged, activeAgents: 2)
        check(waiting == .waitingForAgents(release: release, stagedAppURL: staged, activeAgents: 2), "active agents defer restart")

        let stillRunning = UpdateEligibility.handleAgentCountChange(phase: waiting, activeAgents: 1)
        check(!stillRunning.shouldScheduleGraceTimer && stillRunning.shouldCancelGraceTimer, "1 agent keeps waiting")

        let drained = UpdateEligibility.handleAgentCountChange(phase: stillRunning.phase, activeAgents: 0)
        check(drained.shouldScheduleGraceTimer && !drained.shouldCancelGraceTimer, "0 agents schedules grace timer")

        let newAgentDuringGrace = UpdateEligibility.handleGracePeriodElapsed(phase: drained.phase, activeAgents: 1)
        check(!newAgentDuringGrace.shouldExecuteSwap, "new agent during grace blocks swap")
        check(
            newAgentDuringGrace.phase == .waitingForAgents(release: release, stagedAppURL: staged, activeAgents: 1),
            "stays in waitingForAgents"
        )

        let ready = UpdateEligibility.handleGracePeriodElapsed(phase: drained.phase, activeAgents: 0)
        check(ready.shouldExecuteSwap && ready.phase == .restarting(release: release), "0 agents after grace executes swap")

        let cancelled = UpdateEligibility.handleCancel(phase: waiting, eligibility: eligibility)
        check(cancelled == .available(release, eligible: eligibility), "cancel returns to available")

        let now = Date()
        check(UpdateEligibility.shouldCheckOnWake(lastCheckedAt: nil, now: now), "wake checks if never checked")
        check(!UpdateEligibility.shouldCheckOnWake(lastCheckedAt: now.addingTimeInterval(-1800), now: now), "wake debounced within 1h")
        check(UpdateEligibility.shouldCheckOnWake(lastCheckedAt: now.addingTimeInterval(-3700), now: now), "wake allowed after 1h")
        check(!UpdateEligibility.canPerformAutomaticCheck(rateLimitedUntil: now.addingTimeInterval(600), now: now), "rate-limit blocks auto check")
        check(UpdateEligibility.canPerformAutomaticCheck(rateLimitedUntil: now.addingTimeInterval(-1), now: now), "expired rate-limit allows check")
    }

    test("WindowSession composerDraft persistence and backward compatibility") {
        let docURL = URL(fileURLWithPath: "/tmp/doc.margins")
        let session = WindowSession(
            windows: [.init(url: docURL, frame: "{{0,0},{1000,700}}", miniaturized: false, composerDraft: "Tighten intro")],
            activeURL: docURL
        )
        let data = try JSONEncoder().encode(session)
        let decoded = try JSONDecoder().decode(WindowSession.self, from: data)
        check(decoded.windows.first?.composerDraft == "Tighten intro", "round-trips composerDraft")

        let legacyJSON = Data("""
        {"windows":[{"url":"file:///tmp/doc.margins","frame":"{{0,0},{1000,700}}","miniaturized":false}]}
        """.utf8)
        let legacyDecoded = try JSONDecoder().decode(WindowSession.self, from: legacyJSON)
        check(legacyDecoded.windows.first?.composerDraft == nil, "legacy session without composerDraft decodes cleanly")
    }
}
