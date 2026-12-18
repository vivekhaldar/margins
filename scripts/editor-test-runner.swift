// Shared WKWebView test harness for all Margins editor verification suites.
// Usage: swift scripts/editor-test-runner.swift <find|format|paragraph|threads|typing|concurrency|diff|annotations|conflicts|progress|links|agentui|apps> [args...]
import AppKit
import WebKit

let args = Array(CommandLine.arguments.dropFirst())
guard let suite = args.first else {
    print("Usage: swift scripts/editor-test-runner.swift <find|format|paragraph|threads|typing|concurrency|diff|annotations|conflicts|progress|links|agentui> [args...]")
    exit(2)
}
let suiteArgs = Array(args.dropFirst())
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let output = root.appendingPathComponent("build/verification")

let width: Double = {
    switch suite {
    case "find": return suiteArgs.first.flatMap(Double.init) ?? 1000
    case "format", "paragraph": return 1000
    case "annotations": return suiteArgs.first.flatMap(Double.init) ?? 1100
    default: return 1100
    }
}()
let height: Double = suite == "annotations" ? 850 : 800
let theme = suite == "annotations" ? (suiteArgs.dropFirst().first ?? "dark") : (suiteArgs.contains("--light") ? "light" : "dark")
let editorDir: URL = {
    if ["concurrency", "diff", "typing"].contains(suite), let arg = suiteArgs.first, !arg.hasPrefix("--") {
        return URL(fileURLWithPath: arg, isDirectory: true)
    }
    return root.appendingPathComponent("Sources/MarginsShared/Resources/Editor", isDirectory: true)
}()
let editorHTML = editorDir.appendingPathComponent("editor.html")
guard FileManager.default.fileExists(atPath: editorHTML.path) else {
    print("FAIL: No editor.html in \(editorDir.path)"); exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if suite == "annotations" { app.appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua) }
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
let window = NSWindow(contentRect: webView.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
if suite == "diff" { window.appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua) }
window.title = "Margins · \(suite) verification"
window.contentView = webView
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

@MainActor
func loadScript(_ name: String) throws -> String {
    let body = try String(contentsOf: root.appendingPathComponent("scripts/\(name)"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let expr = body.hasSuffix(";") ? String(body.dropLast()) : body
    return "return await (\n\(expr)\n);"
}

@MainActor
func writeJSON(_ object: Any, name: String) throws -> Data {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: output.appendingPathComponent(name))
    return data
}

@MainActor
func writePNGSnapshot(name: String) async throws {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let image = try await webView.takeSnapshot(configuration: nil)
    if let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
       let png = bitmap.representation(using: .png, properties: [:]) {
        try png.write(to: output.appendingPathComponent(name))
    }
}

@MainActor
func sendNativeText(_ text: String, probeJS: String) async throws {
    for ch in text {
        let s = String(ch)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s,
            isARepeat: false, keyCode: ch == " " ? 49 : 0)!
        window.sendEvent(event)
        _ = try await webView.callAsyncJavaScript(probeJS, arguments: [:], in: nil, contentWorld: .page)
    }
}

@MainActor
func runSimpleSuite(script: String, expected: String) async throws {
    let result = try await webView.callAsyncJavaScript(try loadScript(script), arguments: [:], in: nil, contentWorld: .page)
    guard result as? String == expected else {
        throw NSError(domain: "EditorTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unexpected result: \(String(describing: result))"])
    }
    print(expected)
}

@MainActor
func runAppsSuite() async throws {
    let dir = root.appendingPathComponent("scripts/fixtures/live-apps")
    var fixtures: [String: String] = [:]
    for (key, file) in [("latency", "latency"), ("archmap", "arch-map"), ("critic", "critic")] {
        fixtures[key] = try String(contentsOf: dir.appendingPathComponent("\(file).html"), encoding: .utf8)
    }
    let result = try await webView.callAsyncJavaScript(try loadScript("editor-apps-tests.js"), arguments: ["fixtures": fixtures],
                                                       in: nil, contentWorld: .page)
    guard result as? String == "Editor live apps checks passed" else {
        throw NSError(domain: "EditorTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unexpected result: \(String(describing: result))"])
    }
    print("Editor live apps checks passed")
}

@MainActor
func runTypingSuite() async throws {
    let script = try loadScript("editor-typing-tests.js")
    for zoom in [1.0, 0.5, 1.5, 3.0] {
        webView.pageZoom = zoom
        let result = try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        print("\(Int(zoom * 100))%: \(result ?? "Missing result")")
    }
    webView.pageZoom = 1
    _ = try await webView.callAsyncJavaScript("window.margins.load(''); const doc = document.querySelector('#doc'); doc.focus(); getSelection().setPosition(doc, 0)", arguments: [:], in: nil, contentWorld: .page)
    webView.undoManager?.removeAllActions()
    try await sendNativeText("Native typing", probeJS: "return document.querySelector('#doc').textContent")
    _ = try await webView.callAsyncJavaScript("const doc = document.querySelector('#doc'); if (doc.children.length !== 1 || doc.textContent !== 'Native typing') throw new Error('Native keyboard typing stays in one paragraph: ' + doc.innerHTML)", arguments: [:], in: nil, contentWorld: .page)
    print("Native keyboard typing passed")
    _ = try await webView.callAsyncJavaScript("document.execCommand('undo'); if (document.querySelector('#doc').textContent.trim()) throw new Error('Undo removes initial native typing')", arguments: [:], in: nil, contentWorld: .page)
    _ = try await webView.callAsyncJavaScript("document.execCommand('redo'); document.execCommand('insertText', false, '!'); const doc = document.querySelector('#doc'); if (doc.children.length !== 1 || doc.textContent !== 'Native typing!') throw new Error('Redo restores typing and caret: ' + doc.innerHTML)", arguments: [:], in: nil, contentWorld: .page)
    print("Native typing undo/redo passed")
}

@MainActor
func runConcurrencySuite() async throws {
    let value = try await webView.callAsyncJavaScript(try loadScript("editor-concurrency-tests.js"), arguments: [:], in: nil, contentWorld: .page)
    guard let result = value as? [String: Any], let passed = result["passed"] as? Int else {
        throw NSError(domain: "Concurrency", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing test result"])
    }
    _ = try writeJSON(result, name: "concurrency-test-results.json")
    print("\(passed) editor concurrency checks passed")
}

@MainActor
func runDiffSuite() async throws {
    let value = try await webView.callAsyncJavaScript(try loadScript("editor-diff-tests.js"), arguments: [:], in: nil, contentWorld: .page)
    guard let result = value as? [String: Any], let passed = result["passed"] as? Int else {
        throw NSError(domain: "Diff", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing test result"])
    }
    _ = try await webView.callAsyncJavaScript(#"""
        window.diffPreview = margins.snapshot();
        margins.load('<p>It is easier to use every day.</p>');
        margins.applyEdits(1, [{op: 'replace', blockId: margins.getBlocks().blocks[0].id, html: '<p>It is cheaper to use every day.</p>'}], false);
        const p = document.querySelector('.chg > ins p'), node = p.lastChild, start = node.textContent.indexOf('every');
        document.querySelector('#doc').focus();
        getSelection().setBaseAndExtent(node, start, node, start + 5);
        """#, arguments: [:], in: nil, contentWorld: .page)
    window.makeFirstResponder(webView)
    app.activate(ignoringOtherApps: true)
    webView.undoManager?.removeAllActions()
    try await sendNativeText("each", probeJS: "return MarginsAnnotations.getState().text")
    _ = try await webView.callAsyncJavaScript("if (MarginsAnnotations.getState().text !== 'It is cheaper to use each day.') throw new Error('Native typing in inline diff: ' + MarginsAnnotations.getState().text);", arguments: [:], in: nil, contentWorld: .page)
    webView.undoManager?.undo()
    _ = try await webView.callAsyncJavaScript("if (MarginsAnnotations.getState().text !== 'It is cheaper to use every day.') throw new Error('Native menu undo in inline diff: ' + MarginsAnnotations.getState().text);", arguments: [:], in: nil, contentWorld: .page)
    webView.undoManager?.redo()
    _ = try await webView.callAsyncJavaScript(#"""
        if (MarginsAnnotations.getState().text !== 'It is cheaper to use each day.') throw new Error('Native menu redo in inline diff: ' + MarginsAnnotations.getState().text);
        margins.load(diffPreview.html, diffPreview.annotations);
        document.querySelector('#doc').blur(); getSelection().removeAllRanges();
        await new Promise(resolve => setTimeout(resolve, 150));
        if (![...CSS.highlights.get('margins-added')].some(r => r.toString() === 'cheaper')) throw new Error('Preview is missing the cheaper insertion highlight');
        """#, arguments: [:], in: nil, contentWorld: .page)
    print("Native inline typing and menu undo/redo passed")
    _ = try writeJSON(result, name: "diff-test-results.json")
    try await writePNGSnapshot(name: theme == "light" ? "diff-preview-light.png" : "diff-preview.png")
    print("\(passed) editor diff checks passed")
}

@MainActor
func runAnnotationsSuite() async throws {
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    try await Task.sleep(for: .milliseconds(100))
    let script = try loadScript("editor-annotations-tests.js")
    let raw = try await webView.callAsyncJavaScript("try { \(script) } catch (error) { return {error: error.message, stack: error.stack}; }", arguments: [:], in: nil, contentWorld: .page)
    guard var result = raw as? [String: Any], result["error"] == nil else {
        throw NSError(domain: "Annotations", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(String(describing: raw))"])
    }
    if let demo = result.removeValue(forKey: "demo") as? [String: Any],
       let html = demo["html"] as? String, let annotations = demo["annotations"],
       let runs = demo["runs"] as? [[String: Any]], let run = runs.first {
        let stamp = "2026-10-17T12:00:00Z"
        let intent: [String: Any] = ["id": run["intentId"]!, "kind": "instruction", "step": 1, "text": run["instruction"]!, "createdAt": stamp, "status": "done", "summary": run["summary"]!, "notes": run["notes"]!, "refinements": [], "provider": run["provider"]!, "steps": run["steps"]!]
        let version: [String: Any] = ["id": UUID().uuidString, "number": 1, "html": html, "slug": "local verification fixture", "author": "agent", "detail": "Deterministic demonstration; no AI service call.", "createdAt": stamp, "annotations": annotations, "annotationRuns": runs]
        let doc: [String: Any] = ["format": 2, "id": "dddddddd-dddd-4ddd-8ddd-dddddddddddd", "html": html, "intents": [intent], "versions": [version], "nextStep": 2, "assets": [:], "annotations": annotations, "annotationRuns": runs]
        _ = try writeJSON(doc, name: "attribution-demo.margins")
    }
    result["width"] = Int(width); result["theme"] = theme
    let data = try writeJSON(result, name: "annotations-test-results.json")
    try data.write(to: output.appendingPathComponent("annotations-test-results-\(Int(width))-\(theme).json"))
    print(String(data: data, encoding: .utf8)!)
    for view in ["provenance", "comment", "mixed", "history"] {
        _ = try await webView.callAsyncJavaScript("return await window.annotationDemo(view)", arguments: ["view": view], in: nil, contentWorld: .page)
        try await writePNGSnapshot(name: "annotations-\(view)-\(Int(width))-\(theme).png")
    }
    print("Annotation editor checks and screenshots passed (\(Int(width))px)")
}

final class RunnerDelegate: NSObject, WKNavigationDelegate {
    let suite: String
    init(suite: String) { self.suite = suite }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        print("FAIL: \(error.localizedDescription)"); exit(1)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let currentSuite = suite
        Task { @MainActor in
            do {
                switch currentSuite {
                case "find": try await runSimpleSuite(script: "editor-find-tests.js", expected: "Editor find checks passed")
                case "format": try await runSimpleSuite(script: "editor-format-tests.js", expected: "Editor formatting checks passed")
                case "paragraph": try await runSimpleSuite(script: "editor-paragraph-tests.js", expected: "Editor paragraph checks passed")
                case "threads": try await runSimpleSuite(script: "editor-threads-tests.js", expected: "Editor threads checks passed")
                case "conflicts": try await runSimpleSuite(script: "editor-conflicts-tests.js", expected: "Editor conflicts checks passed")
                case "progress": try await runSimpleSuite(script: "editor-run-progress-tests.js", expected: "Editor run progress checks passed")
                case "links": try await runSimpleSuite(script: "editor-links-media-tests.js", expected: "Editor links and media checks passed")
                case "agentui": try await runSimpleSuite(script: "editor-agent-ui-tests.js", expected: "Editor agent UI checks passed")
                case "apps": try await runAppsSuite()
                case "typing": try await runTypingSuite()
                case "concurrency": try await runConcurrencySuite()
                case "diff": try await runDiffSuite()
                case "annotations": try await runAnnotationsSuite()
                default: print("FAIL: Unknown suite '\(currentSuite)'"); exit(2)
                }
                exit(0)
            } catch { print("FAIL: \(error)"); exit(1) }
        }
    }
}

let delegate = RunnerDelegate(suite: suite)
webView.navigationDelegate = delegate
webView.loadFileURL(editorHTML, allowingReadAccessTo: editorDir)
DispatchQueue.main.asyncAfter(deadline: .now() + (suite == "annotations" ? 55 : 30)) {
    print("FAIL: \(suite) checks timed out"); exit(1)
}
app.run()
