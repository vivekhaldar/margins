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

extension UpdateController {
    static var updatesCacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.vivekhaldar.margins/updates", isDirectory: true)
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
        phase = .downloading(release: release, progress: 0, stage: "Preparing download…")
        installTask = Task { [weak self] in
            guard let self else { return }
            await self.runInstallPipeline(for: release)
        }
    }

    private func runInstallPipeline(for release: UpdateRelease) async {
        let versionDir = Self.updatesCacheRoot.appendingPathComponent(release.version.description, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: versionDir, withIntermediateDirectories: true)
            let (releaseSource, checksumsText) = try await fetchVerificationMetadata(for: release, in: versionDir)
            try Task.checkCancellation()

            let dmgURL = versionDir.appendingPathComponent(release.dmgAsset.name)
            try await downloadFile(from: release.dmgAsset.browserDownloadURL, to: dmgURL, release: release)
            try Task.checkCancellation()

            phase = .verifying(release: release, stage: "Verifying SHA-256…")
            try await Task.detached(priority: .userInitiated) {
                try GitHubReleaseClient.verifyArtifactSHA256(
                    fileURL: dmgURL,
                    filename: release.dmgAsset.name,
                    releaseSource: releaseSource,
                    checksumsText: checksumsText
                )
            }.value
            try Task.checkCancellation()

            phase = .staging(release: release)
            let stagedAppURL = try await Self.extractAndVerifyBundle(
                dmgURL: dmgURL,
                in: versionDir,
                expectedExecutableSHA256: releaseSource?.executableSHA256
            )
            try Task.checkCancellation()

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
            phase = .error(release: release, message: error.localizedDescription)
        }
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

    private func downloadFile(from url: URL, to destination: URL, release: UpdateRelease) async throws {
        var request = URLRequest(url: url)
        request.setValue("Margins-Updater", forHTTPHeaderField: "User-Agent")
        let (bytes, rawResponse) = try await client.session.bytes(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw UpdateClientError.invalidResponse
        }
        guard (200..<300).contains(response.statusCode) else {
            throw UpdateClientError.httpError(response.statusCode)
        }

        let expectedLength = response.expectedContentLength > 0
            ? response.expectedContentLength
            : Int64(release.dmgAsset.size)
        let tempURL = destination.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: tempURL)
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tempURL)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var received: Int64 = 0
        var lastReportedProgress = -1.0

        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            received += 1
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                let progress = expectedLength > 0 ? min(1.0, Double(received) / Double(expectedLength)) : 0
                if progress - lastReportedProgress >= 0.02 || progress >= 1.0 {
                    lastReportedProgress = progress
                    phase = .downloading(release: release, progress: progress, stage: "Downloading \(release.dmgAsset.name)…")
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
        }
        try handle.close()
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
        phase = .downloading(release: release, progress: 1.0, stage: "Download complete")
    }

    private nonisolated static func extractAndVerifyBundle(
        dmgURL: URL,
        in versionDir: URL,
        expectedExecutableSHA256: String?
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let mountDir = versionDir.appendingPathComponent("mount-\(UUID().uuidString)", isDirectory: true)
            let stagingDir = versionDir.appendingPathComponent("staged", isDirectory: true)
            let stagedApp = stagingDir.appendingPathComponent("Margins.app", isDirectory: true)

            try? fm.removeItem(at: stagingDir)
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

            guard let bundleID = Bundle(url: stagedApp)?.bundleIdentifier,
                  bundleID == UpdateEligibility.expectedBundleIdentifier else {
                throw UpdateInstallError.invalidBundle("Staged app bundle identifier does not match Margins.")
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
                cacheDir: versionDir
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
        cacheDir: URL
    ) throws {
        let scriptURL = cacheDir.appendingPathComponent("apply-update.sh")
        let script = """
        #!/bin/bash
        set -euo pipefail
        OLD_PID="$1"
        TARGET_APP="$2"
        STAGED_APP="$3"
        CACHE_DIR="$4"
        BACKUP_APP="${TARGET_APP}.backup"

        for _ in $(seq 1 300); do
            if ! kill -0 "$OLD_PID" 2>/dev/null; then
                break
            fi
            sleep 0.2
        done
        if kill -0 "$OLD_PID" 2>/dev/null; then
            exit 1
        fi

        rm -rf "$BACKUP_APP"
        mv "$TARGET_APP" "$BACKUP_APP"
        if ! mv "$STAGED_APP" "$TARGET_APP"; then
            mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
            exit 1
        fi
        open "$TARGET_APP"
        rm -rf "$BACKUP_APP" "$CACHE_DIR"
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "nohup \"$1\" \"$2\" \"$3\" \"$4\" \"$5\" >/dev/null 2>&1 &",
            "_",
            scriptURL.path,
            String(pid),
            targetAppURL.path,
            stagedAppURL.path,
            cacheDir.path,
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
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = URL(fileURLWithPath: executable).lastPathComponent
            let detail = errText.isEmpty ? "\(name) exited with status \(process.terminationStatus)." : "\(name): \(errText)"
            throw UpdateInstallError.commandFailed(detail)
        }
    }
}
