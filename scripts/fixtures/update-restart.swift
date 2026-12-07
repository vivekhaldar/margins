import AppKit

@main
@MainActor
final class RestartFixture: NSObject, NSApplicationDelegate {
    let target = Bundle.main.bundleURL
    var directory: URL { target.deletingLastPathComponent() }

    static func main() {
        let delegate = RestartFixture()
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "2" {
            // Only the replacement reads the document saved by the original process.
            do {
                let saved = try Data(contentsOf: directory.appendingPathComponent("document"))
                try saved.write(to: directory.appendingPathComponent("reopened"), options: .atomic)
            } catch { fatalError("Could not reopen saved document: \(error)") }
            exit(0)
        }

        Task { @MainActor in
            let cache = directory.appendingPathComponent("updates")
            do {
                try UpdateRestart.start(targetAppURL: target, stagedAppURL: cache.appendingPathComponent("New.app"),
                                        cacheDir: cache, errorMarkerURL: directory.appendingPathComponent("error"))
            } catch { fatalError("Could not start update: \(error)") }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            do {
                try "final edit".write(to: directory.appendingPathComponent("document"), atomically: true, encoding: .utf8)
            } catch { fatalError("Could not save final edit: \(error)") }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
