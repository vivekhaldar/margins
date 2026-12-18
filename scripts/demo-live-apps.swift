// Records a walkthrough in the real editor page to an .mp4.
// Usage: swift scripts/demo-live-apps.swift [--script scripts/demo-X.js] [--agent claude|codex] [--model M] [output.mp4]
//   default script: scripts/demo-live-apps.js, default output: build/verification/<script name>.mp4
// The page runs the shipping editor scripts; a "margins" handler stands in for AppState. Without --agent it
// echoes `ask` messages back as stub threads (no model call). With --agent, each `ask` runs a real turn through
// .build/debug/margins-cli (same prompts and ReplyPolicy as the app, tools off), applies the plan as tracked
// changes and reports the reply in the thread. Recording pauses while the model works.
import AppKit
import AVFoundation
import WebKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
var cliArgs = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = cliArgs.firstIndex(of: name), i + 1 < cliArgs.count else { return nil }
    defer { cliArgs.removeSubrange(i...i + 1) }
    return cliArgs[i + 1]
}
let scriptPath = option("--script") ?? "scripts/demo-live-apps.js"
let agentName = option("--agent")
let agentModel = option("--model")
let scriptName = URL(fileURLWithPath: scriptPath).deletingPathExtension().lastPathComponent
let output = cliArgs.first.map { URL(fileURLWithPath: $0) }
    ?? root.appendingPathComponent("build/verification/\(scriptName == "demo-live-apps" ? "live-apps-demo" : scriptName).mp4")
let editorDir = root.appendingPathComponent("Sources/MarginsShared/Resources/Editor", isDirectory: true)
let width = 1280, height = 800

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.appearance = NSAppearance(named: .aqua)
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
let window = NSWindow(contentRect: webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
window.title = "Margins · live apps demo"
window.contentView = webView
window.makeKeyAndOrderFront(nil)
// A covered or background window gets its timers throttled to ~1 s, which stretches every animation.
// WebKit's occlusion detection is SPI; turn it off when this WebKit has it.
if webView.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) {
    webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
}

/// Stands in for AppState: counts messages and answers `ask` with a thread, like `routeThreadMessage`.
final class StubBridge: NSObject, WKScriptMessageHandler {
    var counts: [String: Int] = [:]
    var recorder: Recorder?
    var step = 100
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        counts[type, default: 0] += 1
        let json = (try? JSONSerialization.data(withJSONObject: counts)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        Task { @MainActor in
            _ = try? await webView.evaluateJavaScript("window.__demoCounts = \(json)")
            switch type {
            case "ask": if agentName != nil { await self.agentTurn(body) } else { await self.answer(body) }
            case "demoZoom": await self.zoom(body)
            case "semanticZoomSource":
                _ = try? await webView.callAsyncJavaScript("window.margins.clearSemanticZoom(id)", arguments: ["id": body["blockId"] ?? NSNull()],
                                                           in: nil, contentWorld: .page)
            default: break
            }
        }
    }

    /// Runs margins-cli and returns (stdout, stderr), with recording paused while the model works.
    @MainActor
    func runCLI(_ arguments: [String]) async -> (String, String) {
        recorder?.pause()
        defer { recorder?.resume() }
        let started = Date()
        let result: (String, String) = await Task.detached {
            let process = Process(), out = Pipe(), err = Pipe()
            process.executableURL = root.appendingPathComponent(".build/debug/margins-cli")
            process.arguments = arguments
            process.standardOutput = out
            process.standardError = err
            do { try process.run() } catch { return ("", "\(error)") }
            let stdout = out.fileHandleForReading.readDataToEndOfFile(), stderr = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (String(decoding: stdout, as: UTF8.self), String(decoding: stderr, as: UTF8.self))
        }.value
        print(String(format: "  model call: %.0fs (cut from the video)", Date().timeIntervalSince(started)))
        return result
    }

    func thread(_ body: [String: Any], status: String, reply: String, changes: Int = 0) -> [String: Any] {
        ["id": (body["thread"] as? String ?? "").lowercased(), "quote": body["quote"] as? String ?? "", "anchor": body["anchor"] as? String ?? "",
         "focus": body["focus"] as? [String] ?? [], "messages": [[
            "id": UUID().uuidString.lowercased(), "step": step, "text": body["message"] as? String ?? "",
            "provider": agentName.map { "\($0) via margins-cli" } ?? "demo", "status": status, "reply": reply, "summary": "", "notes": [],
            "files": [], "cloud": false, "changes": changes, "error": "", "waiting": false, "activity": "Reading the section…", "steps": [],
         ]]]
    }

    /// Every thread seen so far, newest state last; the editor gets the whole list each time, like `pushThreads`.
    var threads: [[String: Any]] = []

    func setThreads(_ list: [[String: Any]]) async {
        for item in list {
            if let i = threads.firstIndex(where: { $0["id"] as? String == item["id"] as? String }) { threads[i] = item } else { threads.append(item) }
        }
        _ = try? await webView.callAsyncJavaScript("window.margins.setThreads(list)", arguments: ["list": threads], in: nil, contentWorld: .page)
    }

    /// A real turn: the document's blocks and the thread message go through margins-cli (prompts + ReplyPolicy).
    @MainActor
    func agentTurn(_ body: [String: Any]) async {
        step += 1
        await setThreads([thread(body, status: "working", reply: "")])
        try? await Task.sleep(for: .milliseconds(1500))
        let blocks = (try? await webView.callAsyncJavaScript("return window.margins.getBlocks().blocks", arguments: [:], in: nil,
                                                             contentWorld: .page)) as? [[String: Any]] ?? []
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("margins-demo-blocks.json")
        try? JSONSerialization.data(withJSONObject: blocks.map { ["id": $0["id"] ?? "", "html": $0["html"] ?? ""] }).write(to: file)
        var args = ["edit", agentName ?? "claude", "--blocks", file.path, "--quote", body["quote"] as? String ?? ""]
        if let focus = body["focus"] as? [String], !focus.isEmpty { args += ["--focus", focus.joined(separator: ",")] }
        if let agentModel { args += ["--model", agentModel] }
        if let replay = body["firstPlan"] as? String { args += ["--first-plan", "scripts/fixtures/doc-first/\(replay).json"] }
        let (stdout, stderr) = await runCLI(args + [body["message"] as? String ?? ""])
        let policy = stderr.split(separator: "\n").first { $0.hasPrefix("reply policy:") }.map(String.init) ?? "no policy line"
        guard let plan = (try? JSONSerialization.jsonObject(with: Data(stdout.utf8))) as? [String: Any] else {
            print("  agent failed: \(stderr.suffix(400))")
            await setThreads([thread(body, status: "done", reply: "Agent call failed: \(stderr.suffix(160))")])
            return
        }
        let edits = plan["edits"] as? [[String: Any]] ?? []
        let reply = plan["reply"] as? String ?? ""
        print("  \(policy) · \(edits.count) edits · reply: \(reply)")
        _ = try? await webView.callAsyncJavaScript("window.margins.applyEdits(step, edits, false)", arguments: ["step": step, "edits": edits],
                                                   in: nil, contentWorld: .page)
        await setThreads([thread(body, status: edits.isEmpty ? "done" : "pending", reply: reply, changes: edits.count)])
        let report: [String: Any] = ["policy": policy, "edits": edits.count, "reply": reply, "step": step]
        _ = try? await webView.callAsyncJavaScript("window.__demoTurns = (window.__demoTurns || []).concat([turn])", arguments: ["turn": report],
                                                   in: nil, contentWorld: .page)
    }

    /// A real semantic zoom summary through margins-cli, shown in the editor.
    @MainActor
    func zoom(_ body: [String: Any]) async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("margins-demo-zoom.html")
        try? (body["html"] as? String ?? "").write(to: file, atomically: true, encoding: .utf8)
        var args = ["zoom", agentName ?? "claude", "--html", file.path, "--stop", "\(body["stop"] as? Int ?? 50)"]
        if let agentModel { args += ["--model", agentModel] }
        let (stdout, stderr) = await runCLI(args)
        if stdout.isEmpty { print("  zoom failed: \(stderr.suffix(400))") }
        _ = try? await webView.callAsyncJavaScript("window.margins.setSemanticZoom(html, stop); window.__demoZoomed = true",
                                                   arguments: ["html": stdout, "stop": body["stop"] as? Int ?? 50], in: nil, contentWorld: .page)
    }

    @MainActor
    func answer(_ body: [String: Any]) async {
        try? await Task.sleep(for: .milliseconds(400))
        await setThreads([thread(body, status: "working", reply: "")])
        try? await Task.sleep(for: .milliseconds(1800))
        let reply = "Stubbed reply (no model in this recording). In the app, the agent's critique of “\(body["quote"] as? String ?? "")” "
            + "arrives here, exactly as for a thread you start by hand."
        await setThreads([thread(body, status: "done", reply: reply)])
    }
}

/// Appends web view snapshots to an H.264 movie, timestamped by wall-clock time.
@MainActor
final class Recorder {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    var start: Date?
    var recording = true
    var pausedAt: Date?
    var skipped: TimeInterval = 0

    func pause() { if pausedAt == nil { pausedAt = Date() } }
    func resume() {
        guard let pausedAt else { return }
        skipped += Date().timeIntervalSince(pausedAt)
        self.pausedAt = nil
    }

    init(url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width * 2, AVVideoHeightKey: height * 2,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000],
        ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width * 2, kCVPixelBufferHeightKey as String: height * 2,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
    }

    func capture() async {
        guard pausedAt == nil, let image = try? await webView.takeSnapshot(configuration: nil),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width * 2, height: height * 2, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        ctx?.setFillColor(.white)
        ctx?.fill(CGRect(x: 0, y: 0, width: width * 2, height: height * 2))
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: width * 2, height: height * 2))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let now = Date()
        if start == nil { start = now }
        adaptor.append(buffer, withPresentationTime: CMTime(seconds: now.timeIntervalSince(start!) - skipped, preferredTimescale: 600))
    }

    func run() async {
        while recording {
            let tick = Date()
            await capture()
            let wait = max(0, 1.0 / 20 - Date().timeIntervalSince(tick))
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
        }
    }

    func finish() async {
        recording = false
        input.markAsFinished()
        await writer.finishWriting()
    }
}

let stub = StubBridge()
config.userContentController.add(stub, name: "margins")

final class Delegate: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                var fixtures: [String: String] = [:]
                let dir = root.appendingPathComponent("scripts/fixtures/live-apps")
                for (key, file) in [("latency", "latency"), ("archmap", "arch-map"), ("critic", "critic")] {
                    fixtures[key] = try String(contentsOf: dir.appendingPathComponent("\(file).html"), encoding: .utf8)
                }
                let body = try String(contentsOf: root.appendingPathComponent(scriptPath), encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let script = "return await (\n\(body.hasSuffix(";") ? String(body.dropLast()) : body)\n);"
                let recorder = try Recorder(url: output)
                stub.recorder = recorder
                let loop = Task { await recorder.run() }
                let result = try await webView.callAsyncJavaScript(script, arguments: ["fixtures": fixtures], in: nil, contentWorld: .page)
                await recorder.finish()
                print("Demo result: \(result ?? "none")")
                loop.cancel()
                print("Wrote \(output.path)")
                exit(recorder.writer.status == .completed ? 0 : 1)
            } catch { print("FAIL: \(error)"); exit(1) }
        }
    }
}

let delegate = Delegate()
webView.navigationDelegate = delegate
webView.loadFileURL(editorDir.appendingPathComponent("editor.html"), allowingReadAccessTo: editorDir)
DispatchQueue.main.asyncAfter(deadline: .now() + (agentName == nil ? 240 : 1800)) { print("FAIL: demo timed out"); exit(1) }
app.run()
