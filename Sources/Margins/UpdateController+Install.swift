import AppKit
import Foundation
import MarginsCore

enum UpdateInstallError: Error, LocalizedError {
    case ineligible(UpdateIneligibilityReason)
    case commandFailed(String)
    case invalidBundle(String)

    var errorDescription: String? {
        switch self {
        case .ineligible(let reason): return reason.userMessage
        case .commandFailed(let msg): return msg
        case .invalidBundle(let msg): return msg
        }
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedFallback: Int64
    private let onProgress: @Sendable (Double) -> Void
    private var lastReported = -1.0

    init(expectedFallback: Int64, onProgress: @escaping @Sendable (Double) -> Void) {
        self.expectedFallback = expectedFallback
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedFallback
        guard total > 0 else { return }
        let progress = min(1.0, Double(totalBytesWritten) / Double(total))
        if progress - lastReported >= 0.02 || progress >= 1.0 {
            lastReported = progress
            onProgress(progress)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Handled by URLSession.download(for:delegate:).
    }
}

extension UpdateController {
    static var updatesCacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.vivekhaldar.margins/updates", isDirectory: true)
    }

    static var swapErrorMarkerURL: URL {
        updatesCacheRoot.appendingPathComponent("last-swap-error.txt")
    }

    func surfacePendingSwapErrorIfAny() {
        let marker = Self.swapErrorMarkerURL
        guard let text = try? String(contentsOf: marker, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return }
        try? FileManager.default.removeItem(at: marker)
        phase = .error(release: nil, message: text)
    }

    func cleanupStaleUpdateCaches() {
        let root = Self.updatesCacheRoot
        let markerName = Self.swapErrorMarkerURL.lastPathComponent
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
            for item in items where item.lastPathComponent != markerName {
                try? fm.removeItem(at: item)
            }
        }
    }

    func startUpdate(_ release: UpdateRelease) {
        guard !isBusyInstalling() else { return }
        switch installEligibility {
        case .ineligible(let reason):
            phase = .error(release: release, message: reason.userMessage)
            return
        case .eligible:
            break
        }
        installTask?.cancel()
        graceTimerTask?.cancel()
        graceTimerTask = nil
        let attemptID = UUID()
        activeInstallID = attemptID
        phase = .downloading(release: release, progress: 0, stage: "Preparing download…")
        installTask = Task { [weak self] in
            guard let self else { return }
            await self.runInstallPipeline(for: release, attemptID: attemptID)
        }
    }

    private func runInstallPipeline(for release: UpdateRelease, attemptID: UUID) async {
        let versionDir = Self.updatesCacheRoot.appendingPathComponent(release.version.description, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: versionDir, withIntermediateDirectories: true)
            let (releaseSource, checksumsText) = try await fetchVerificationMetadata(for: release, in: versionDir)
            try ensureActive(attemptID)

            let dmgURL = versionDir.appendingPathComponent(release.dmgAsset.name)
            try await downloadFile(from: release.dmgAsset.browserDownloadURL, to: dmgURL, release: release, attemptID: attemptID)
            try ensureActive(attemptID)

            phase = .verifying(release: release, stage: "Verifying SHA-256…")
            try await Task.detached(priority: .userInitiated) {
                try GitHubReleaseClient.verifyArtifactSHA256(
                    fileURL: dmgURL,
                    filename: release.dmgAsset.name,
                    releaseSource: releaseSource,
                    checksumsText: checksumsText
                )
            }.value
            try ensureActive(attemptID)

            phase = .staging(release: release)
            let stagedAppURL = try await Self.extractAndVerifyBundle(
                dmgURL: dmgURL,
                in: versionDir,
                expectedVersion: release.version,
                currentVersion: currentVersion,
                expectedExecutableSHA256: releaseSource?.executableSHA256
            )
            try ensureActive(attemptID)

            let activeAgents = DocumentWindows.shared.activeInterruptibleAgentCount
            let nextPhase = UpdateEligibility.phaseAfterStaging(
                release: release,
                stagedAppURL: stagedAppURL,
                activeAgents: activeAgents
            )
            phase = nextPhase
            if case .restarting = nextPhase {
                finishSwapAndTerminate(release: release, stagedAppURL: stagedAppURL)
            }
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled || activeInstallID != attemptID {
                return
            }
            phase = .error(release: release, message: error.localizedDescription)
        }
    }

    private func ensureActive(_ attemptID: UUID) throws {
        try Task.checkCancellation()
        guard activeInstallID == attemptID else { throw CancellationError() }
    }

    private func fetchVerificationMetadata(
        for release: UpdateRelease,
        in versionDir: URL
    ) async throws -> (ReleaseSourceMetadata?, String?) {
        var releaseSource: ReleaseSourceMetadata?
        if let sourceAsset = release.releaseSourceAsset {
            let data = try await client.fetchData(from: sourceAsset.browserDownloadURL)
            try data.write(to: versionDir.appendingPathComponent("RELEASE-SOURCE.json"), options: .atomic)
            let decoded = try JSONDecoder().decode(ReleaseSourceMetadata.self, from: data)
            try GitHubReleaseClient.verifyMinimumMacOS(decoded)
            releaseSource = decoded
        }
        var checksumsText: String?
        if let sumsAsset = release.checksumsAsset {
            let data = try await client.fetchData(from: sumsAsset.browserDownloadURL)
            try data.write(to: versionDir.appendingPathComponent("SHA256SUMS.txt"), options: .atomic)
            checksumsText = String(data: data, encoding: .utf8)
        }
        return (releaseSource, checksumsText)
    }

    private func downloadFile(
        from url: URL,
        to destination: URL,
        release: UpdateRelease,
        attemptID: UUID
    ) async throws {
        var request = URLRequest(url: url)
        request.setValue("Margins-Updater", forHTTPHeaderField: "User-Agent")
        let delegate = DownloadProgressDelegate(expectedFallback: Int64(release.dmgAsset.size)) { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.activeInstallID == attemptID else { return }
                self.phase = .downloading(
                    release: release,
                    progress: progress,
                    stage: "Downloading \(release.dmgAsset.name)…"
                )
            }
        }
        let (tempURL, rawResponse) = try await client.session.download(for: request, delegate: delegate)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw UpdateClientError.invalidResponse
        }
        guard (200..<300).contains(response.statusCode) else {
            throw UpdateClientError.httpError(response.statusCode)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
        if activeInstallID == attemptID {
            phase = .downloading(release: release, progress: 1.0, stage: "Download complete")
        }
    }

    private nonisolated static func extractAndVerifyBundle(
        dmgURL: URL,
        in versionDir: URL,
        expectedVersion: SemanticVersion,
        currentVersion: SemanticVersion,
        expectedExecutableSHA256: String?
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let attemptToken = UUID().uuidString
            let mountDir = versionDir.appendingPathComponent("mount-\(attemptToken)", isDirectory: true)
            let stagingDir = versionDir.appendingPathComponent("staged-\(attemptToken)", isDirectory: true)
            let stagedApp = stagingDir.appendingPathComponent("Margins.app", isDirectory: true)

            try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            defer {
                _ = try? runCommand("/usr/bin/hdiutil", ["detach", mountDir.path, "-quiet", "-force"])
                try? fm.removeItem(at: mountDir)
            }

            try runCommand("/usr/bin/hdiutil", [
                "attach", dmgURL.path, "-readonly", "-nobrowse", "-mountpoint", mountDir.path, "-quiet",
            ])
            let mountedApp = mountDir.appendingPathComponent("Margins.app", isDirectory: true)
            guard fm.fileExists(atPath: mountedApp.path) else {
                throw UpdateInstallError.invalidBundle("Margins.app was not found inside the disk image.")
            }
            try runCommand("/usr/bin/ditto", [mountedApp.path, stagedApp.path])
            try runCommand("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedApp.path])

            guard let bundle = Bundle(url: stagedApp),
                  bundle.bundleIdentifier == UpdateEligibility.expectedBundleIdentifier else {
                throw UpdateInstallError.invalidBundle("Staged app bundle identifier does not match Margins.")
            }
            let shortVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            guard let stagedVersion = SemanticVersion(parsing: shortVersion),
                  stagedVersion == expectedVersion,
                  stagedVersion > currentVersion else {
                throw UpdateInstallError.invalidBundle(
                    "Staged app version (\(shortVersion)) did not match expected version \(expectedVersion)."
                )
            }
            if let expected = expectedExecutableSHA256?.lowercased(), !expected.isEmpty {
                let executable = stagedApp.appendingPathComponent("Contents/MacOS/Margins")
                let actual = try GitHubReleaseClient.sha256Hex(ofFile: executable)
                guard actual == expected else {
                    throw UpdateClientError.checksumMismatch(
                        filename: "Margins",
                        expected: expected,
                        actual: actual
                    )
                }
            }
            return stagedApp
        }.value
    }

    func finishSwapAndTerminate(release: UpdateRelease, stagedAppURL: URL) {
        guard case .eligible(let targetAppURL) = installEligibility else {
            phase = .error(release: release, message: UpdateIneligibilityReason.readOnlyLocation.userMessage)
            return
        }
        let versionDir = Self.updatesCacheRoot.appendingPathComponent(release.version.description, isDirectory: true)
        do {
            try Self.spawnSwapHelper(
                pid: ProcessInfo.processInfo.processIdentifier,
                targetAppURL: targetAppURL,
                stagedAppURL: stagedAppURL,
                cacheDir: versionDir,
                errorMarkerURL: Self.swapErrorMarkerURL
            )
            NSApp.terminate(nil)
        } catch {
            phase = .error(release: release, message: "Could not start update helper: \(error.localizedDescription)")
        }
    }

    private nonisolated static func spawnSwapHelper(
        pid: Int32,
        targetAppURL: URL,
        stagedAppURL: URL,
        cacheDir: URL,
        errorMarkerURL: URL
    ) throws {
        let scriptURL = cacheDir.appendingPathComponent("apply-update.sh")
        let script = """
        #!/bin/bash
        set -euo pipefail
        OLD_PID="$1"
        TARGET_APP="$2"
        STAGED_APP="$3"
        CACHE_DIR="$4"
        ERROR_MARKER="$5"
        BACKUP_APP="${TARGET_APP}.backup"

        for _ in $(seq 1 1500); do
            if ! kill -0 "$OLD_PID" 2>/dev/null; then
                break
            fi
            sleep 0.2
        done
        if kill -0 "$OLD_PID" 2>/dev/null; then
            exit 1
        fi

        relaunch_on_failure() {
            local msg="$1"
            printf '%s\n' "$msg" > "$ERROR_MARKER" 2>/dev/null || true
            open "$TARGET_APP" 2>/dev/null || true
            rm -rf "$CACHE_DIR" 2>/dev/null || true
            exit 1
        }

        rm -rf "$BACKUP_APP" 2>/dev/null || true
        if ! mv "$TARGET_APP" "$BACKUP_APP" 2>/dev/null; then
            relaunch_on_failure "macOS prevented replacing Margins.app in place. Download the update from GitHub instead."
        fi
        if ! mv "$STAGED_APP" "$TARGET_APP" 2>/dev/null; then
            rm -rf "$TARGET_APP" 2>/dev/null || true
            mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
            relaunch_on_failure "Could not move the updated Margins.app into place. Download the update from GitHub instead."
        fi
        rm -f "$ERROR_MARKER" 2>/dev/null || true
        open "$TARGET_APP"
        rm -rf "$BACKUP_APP" "$CACHE_DIR"
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "nohup \"$1\" \"$2\" \"$3\" \"$4\" \"$5\" \"$6\" >/dev/null 2>&1 &",
            "_",
            scriptURL.path,
            String(pid),
            targetAppURL.path,
            stagedAppURL.path,
            cacheDir.path,
            errorMarkerURL.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    private nonisolated static func runCommand(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe
        try process.run()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = URL(fileURLWithPath: executable).lastPathComponent
            let detail = errText.isEmpty ? "\(name) exited with status \(process.terminationStatus)." : "\(name): \(errText)"
            throw UpdateInstallError.commandFailed(detail)
        }
    }
}
