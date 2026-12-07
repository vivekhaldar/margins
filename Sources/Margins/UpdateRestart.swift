import AppKit

enum UpdateRestart {
    @MainActor
    static func start(targetAppURL: URL, stagedAppURL: URL, cacheDir: URL, errorMarkerURL: URL) throws {
        try spawnSwapHelper(
            pid: ProcessInfo.processInfo.processIdentifier,
            targetAppURL: targetAppURL,
            stagedAppURL: stagedAppURL,
            cacheDir: cacheDir,
            errorMarkerURL: errorMarkerURL
        )
        // terminateLater runs a nested AppKit loop. Leave the current main-actor task
        // before requesting quit so our delegate's async save can run and reply.
        let timer = Timer(timeInterval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func spawnSwapHelper(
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
            echo "Margins took too long to quit. The update was canceled. Please try again." > "$ERROR_MARKER"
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
}
