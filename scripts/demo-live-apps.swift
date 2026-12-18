// Records a walkthrough of live apps in the real editor page to an .mp4.
// Usage: swift scripts/demo-live-apps.swift [output.mp4]   (default: build/verification/live-apps-demo.mp4)
// The page runs the shipping editor scripts; a stub "margins" handler stands in for AppState and
// echoes `ask` messages back as threads (no model call).
import AppKit
import AVFoundation
import WebKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let output = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
    ?? root.appendingPathComponent("build/verification/live-apps-demo.mp4")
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

/// Stands in for AppState: counts messages and answers `ask` with a thread, like `routeThreadMessage`.
final class StubBridge: NSObject, WKScriptMessageHandler {
    var counts: [String: Int] = [:]
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        counts[type, default: 0] += 1
        let json = (try? JSONSerialization.data(withJSONObject: counts)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        Task { @MainActor in
            _ = try? await webView.evaluateJavaScript("window.__demoCounts = \(json)")
            if type == "ask" { await self.answer(body) }
        }
    }

    @MainActor
    func answer(_ body: [String: Any]) async {
        let quote = body["quote"] as? String ?? ""
        func thread(_ status: String, reply: String) -> [String: Any] {
            ["id": (body["thread"] as? String ?? "").lowercased(), "quote": quote, "anchor": body["anchor"] as? String ?? "",
             "focus": body["focus"] as? [String] ?? [], "messages": [[
                "id": UUID().uuidString.lowercased(), "step": 1, "text": body["message"] as? String ?? "", "provider": "demo",
                "status": status, "reply": reply, "summary": "", "notes": [], "files": [], "cloud": false, "changes": 0,
                "error": "", "waiting": false, "activity": "Reading the section…", "steps": [],
             ]]]
        }
        try? await Task.sleep(for: .milliseconds(400))
        _ = try? await webView.callAsyncJavaScript("window.margins.setThreads(list)", arguments: ["list": [thread("working", reply: "")]],
                                                   in: nil, contentWorld: .page)
        try? await Task.sleep(for: .milliseconds(1800))
        let reply = "Stubbed reply (no model in this recording). In the app, the agent's critique of “\(quote)” arrives here, "
            + "exactly as for a thread you start by hand."
        _ = try? await webView.callAsyncJavaScript("window.margins.setThreads(list)", arguments: ["list": [thread("done", reply: reply)]],
                                                   in: nil, contentWorld: .page)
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
        guard let image = try? await webView.takeSnapshot(configuration: nil),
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
        adaptor.append(buffer, withPresentationTime: CMTime(seconds: now.timeIntervalSince(start!), preferredTimescale: 600))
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
                let body = try String(contentsOf: root.appendingPathComponent("scripts/demo-live-apps.js"), encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let script = "return await (\n\(body.hasSuffix(";") ? String(body.dropLast()) : body)\n);"
                let recorder = try Recorder(url: output)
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
DispatchQueue.main.asyncAfter(deadline: .now() + 240) { print("FAIL: demo timed out"); exit(1) }
app.run()
