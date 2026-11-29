import Foundation
@testable import MarginsCore

func runDocumentAndWorkspaceTests() {
    // MARK: YouTube sources
    check(YouTube.videoIDs(in: "summarize https://www.youtube.com/watch?v=4Go39b2Vq9I&pp=ugUEEgJlbtIHCQ%3D and https://youtu.be/qeMMnOiF51A?t=3") == ["4Go39b2Vq9I", "qeMMnOiF51A"], "youtube ids: watch + youtu.be")
    check(YouTube.videoIDs(in: "youtube.com/watch?feature=x&v=abcdefghijk youtube.com/shorts/ABCDEFGHIJK https://www.youtube.com/watch?v=abcdefghijk") == ["abcdefghijk", "ABCDEFGHIJK"], "youtube ids: v= not first, shorts, dedupe")
    check(YouTube.videoIDs(in: "https://example.com/watch?v=abcdefghijk youtube.com/watch?v=tooshort") == [], "youtube ids: ignore non-youtube and bad ids")
    check(YouTube.apiKey(inWatchPage: #"x "INNERTUBE_API_KEY": "AIzaKEY_1" y"#) == "AIzaKEY_1", "innertube key extracted")
    let ytXML = #"<?xml version="1.0"?><transcript><text start="0.1" dur="2">So, AI solved</text><text start="1.2" dur="2">a math problem &amp;#39;s here.</text><text start="9.0" dur="1">New &lt;b&gt;thought&lt;/b&gt;</text></transcript>"#
    check(YouTube.transcript(fromXML: ytXML) == "So, AI solved a math problem 's here.\n\nNew thought", "transcript: entities, tags, pause paragraphs")
    check(YouTube.transcript(fromXML: #"<timedtext><body><p t="0" d="1">one</p><p t="1500" d="1">two</p></body></timedtext>"#) == "one two", "transcript: srv3 cues")
    let ytTracks = [YouTube.Track(language: "ar", auto: true, url: "a"), YouTube.Track(language: "en", auto: true, url: "b"), YouTube.Track(language: "en", auto: false, url: "c")]
    check(YouTube.pick(ytTracks, languages: ["en"])?.url == "c", "tracks: human English first")
    check(YouTube.pick(Array(ytTracks.prefix(2)), languages: ["fr", "en"])?.url == "b", "tracks: then auto in preferred language")
    let srcPrompt = PromptBuilder.editPrompt(blocks: [], instruction: "summarize", sources: [SourceMaterial(url: "https://www.youtube.com/watch?v=x", title: "Talk", byline: "Chan · 9:54", kind: "YouTube transcript (en)", text: "hello world")])
    check(srcPrompt.contains("SOURCE MATERIAL") && srcPrompt.contains("[S1] Talk — Chan · 9:54") && srcPrompt.contains("<<<\nhello world\n>>>"), "prompt includes fetched sources")
    check(srcPrompt.range(of: "SOURCE MATERIAL")!.lowerBound < srcPrompt.range(of: "INSTRUCTION")!.lowerBound, "sources precede instruction")

    // inline discussion
    let withReply = try! EditPlanParser.parse(#"{"slug":"q","summary":"s","notes":[],"edits":[],"reply":"It means X."}"#)
    check(withReply.reply == "It means X." && withReply.edits.isEmpty, "plan: reply decoded")
    check(try! EditPlanParser.parse(#"{"slug":"q","summary":"s","notes":[],"edits":[]}"#).reply == "", "plan: missing reply defaults to empty")
    let dp = PromptBuilder.discussPrompt(blocks: [Block(id: "b1", html: "<p>Alpha beta.</p>"), Block(id: "b2", html: "<p>Gamma.</p>")],
                                         focus: ["b2"], quote: "  Gamma. ",
                                         history: [.init(message: "Explain", reply: "It is a letter.", changed: ""),
                                                   .init(message: "Shorter", reply: "Done.", changed: "Trimmed b2")],
                                         message: "Is it accurate?")
    check(dp.contains("SELECTED PASSAGE (in [b2])\n«Gamma.»"), "discuss: quote and location")
    check(dp.contains("Author: Explain\nYou: It is a letter.") && dp.contains("(You edited the document: Trimmed b2)"), "discuss: thread history")
    check(dp.range(of: "EARLIER IN THIS THREAD")!.lowerBound < dp.range(of: "AUTHOR'S MESSAGE\nIs it accurate?")!.lowerBound, "discuss: history precedes message")
    check(!PromptBuilder.discussPrompt(blocks: [], focus: [], quote: "x", history: [], message: "m").contains("EARLIER IN THIS THREAD"), "discuss: no history section when empty")
    test("selection content requests write into the document") {
        let blocks = [Block(id: "b1", html: "<h2>Executives need two kinds of competence</h2>"),
                      Block(id: "b2", html: "<p>Leaders need technical judgment and organizational skill.</p>"),
                      Block(id: "b3", html: "<h2>Career progress</h2>")]
        let prompt = PromptBuilder.discussPrompt(blocks: blocks, focus: ["b1"], quote: "Executives need two kinds of competence",
                                                history: [], message: "say more about this")
        check(prompt.contains("AUTHOR'S MESSAGE\nsay more about this"), "selection expansion preserves the author's request")
        check(prompt.contains("[b2] <p>Leaders need technical judgment and organizational skill.</p>") &&
              prompt.contains("[b3] <h2>Career progress</h2>"), "expansion receives existing section content and its boundary")
        check(prompt.contains("Return document edits; a reply alone") && prompt.contains("use insertAfter"),
              "content requests require insertions rather than a sidebar-only answer")
        check(prompt.contains("keep it as a heading") && prompt.contains("nearby existing block in that section"),
              "selected headings can be expanded after their existing section content")
        check(prompt.contains("explicitly asks for a reply without editing") && prompt.contains("is this accurate?"),
              "explicit reply-only requests and assessments retain discussion behavior")
        check(!prompt.contains("If the message is a question, or asks for an explanation"),
              "no conflicting rule routes all explanations to replies")
        let workspace = URL(fileURLWithPath: "/tmp/margins-prompt-test")
        for policy in AgentToolPolicy.allCases {
            let system = PromptBuilder.system(tools: AgentContext(policy: policy, workspace: workspace))
            check(system.contains("document is your primary output") && system.contains("substantive content in edits[].html"),
                  "document output contract applies with tools \(policy.rawValue)")
        }
        check(PromptBuilder.system.contains("An explicit request to answer without editing takes precedence"),
              "one-shot providers also honor reply-only requests")
    }
    var threaded = Intent(step: 3, text: "Explain")
    threaded.thread = UUID(); threaded.quote = "Gamma."; threaded.anchor = "b2"; threaded.focus = ["b2"]; threaded.reply = "A letter."
    var tdoc = MarginsDocument(); tdoc.intents = [threaded]
    let tback = try! MarginsDocument.decode(try! tdoc.encoded())
    let ti = tback.intents.first!
    check(ti.thread == threaded.thread && ti.quote == "Gamma." && ti.anchor == "b2" && ti.focus == ["b2"] && ti.reply == "A letter.", "intent thread fields round-trip")
    let legacyIntent = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"instruction","step":1,"text":"t","createdAt":"2024-01-01T00:00:00Z","status":"done","summary":"","notes":[],"refinements":[],"provider":""}"#
    let isoDec = JSONDecoder(); isoDec.dateDecodingStrategy = .iso8601
    let li = try! isoDec.decode(Intent.self, from: Data(legacyIntent.utf8))
    check(li.thread == nil && li.reply == nil && li.focus == nil, "legacy intent decodes without thread fields")

    // --- project folder ---
    do {
        var d = MarginsDocument(html: "<p>x</p>")
        d.projectFolder = "/tmp/proj"
        let back = try JSONDecoder().decode(MarginsDocument.self, from: JSONEncoder().encode(d))
        check(back.projectFolder == "/tmp/proj", "projectFolder round-trips")
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(MarginsDocument(html: "<p>x</p>"))) as! [String: Any]
        legacy.removeValue(forKey: "projectFolder")
        let old = try JSONDecoder().decode(MarginsDocument.self, from: JSONSerialization.data(withJSONObject: legacy))
        check(old.projectFolder == nil, "legacy doc decodes without projectFolder")
        var it = Intent(step: 1, text: "t", provider: "p"); it.files = ["a.swift"]
        let itBack = try JSONDecoder().decode(Intent.self, from: JSONEncoder().encode(it))
        check(itBack.files == ["a.swift"], "Intent.files round-trips")

        let ws = URL(fileURLWithPath: "/tmp/proj")
        let proj = PromptBuilder.system(tools: AgentContext(policy: .full, workspace: ws, project: true, onEvent: { _ in }, askPermission: { _ in .deny }))
        check(proj.contains("author's project at /tmp/proj") && proj.contains("implement features"), "system prompt: project wording")
        check(proj.contains("Full agent"), "system prompt: tells author to switch to Full agent when blocked")
        let scratch = PromptBuilder.system(tools: AgentContext(policy: .research, workspace: ws, onEvent: { _ in }, askPermission: { _ in .deny }))
        check(scratch.contains("belongs to this document") && scratch.contains("Project Folder"), "system prompt: scratch workspace wording")
        let dp = PromptBuilder.discussPrompt(blocks: [Block(id: "b1", html: "<p>todo</p>")], focus: ["b1"], quote: "todo",
                                             history: [], message: "implement this", sources: [])
        check(dp.contains("work outside the document"), "discussPrompt: outside-work bullet")

        check(ProjectChanges.paths(porcelainZ: " M a.txt\0?? new/b.txt\0R  c2.txt\0c.txt\0D  gone.txt\0") == ["a.txt", "new/b.txt", "c2.txt", "gone.txt"],
              "porcelain -z parsing incl. renames")

        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("margins-pc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        func sh(_ a: [String]) { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/env"); p.arguments = ["git", "-C", repo.path] + a
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try? p.run(); p.waitUntilExit() }
        sh(["init", "-q"])
        try "one".write(to: repo.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try "dirty".write(to: repo.appendingPathComponent("dirty.txt"), atomically: true, encoding: .utf8)
        sh(["add", "."]); sh(["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init"])
        try "dirty2".write(to: repo.appendingPathComponent("dirty.txt"), atomically: true, encoding: .utf8)
        let before = ProjectChanges.snapshot(repo)
        check(before?.keys.sorted() == ["dirty.txt"], "snapshot lists pre-existing dirty file")
        Thread.sleep(forTimeInterval: 0.02)
        try "two".write(to: repo.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "new".write(to: repo.appendingPathComponent("src/new.swift"), atomically: true, encoding: .utf8)
        let after = ProjectChanges.snapshot(repo)
        check(after.map { ProjectChanges.changed(from: before!, to: $0) } == ["keep.txt", "src/new.swift"], "changed files exclude untouched dirty file")
        check(ProjectChanges.snapshot(FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID())")) == nil, "non-repo → nil")
    } catch { check(false, "project folder tests threw \(error)") }

    // --- unrestricted policy ---
    do {
        let ws = URL(fileURLWithPath: "/tmp/ws")
        check(CodexExecProvider.policyArguments(.unrestricted).contains("danger-full-access"), "unrestricted: codex no sandbox")
        check(ClaudeCodeProvider.policyArguments(.unrestricted).contains("--dangerously-skip-permissions"), "unrestricted: claude skips permissions")
        check(AgentContext(policy: .unrestricted, workspace: ws).autoDecision(for: .delete) == .allowAlways, "unrestricted allows all")
        check(AgentToolPolicy.unrestricted.canWrite && AgentToolPolicy.full.canWrite && !AgentToolPolicy.research.canWrite, "canWrite")
        let u = PromptBuilder.system(tools: AgentContext(policy: .unrestricted, workspace: ws))
        check(u.contains("not sandboxed") && u.contains("Never use sudo"), "unrestricted prompt allows outside work")
        let f = PromptBuilder.system(tools: AgentContext(policy: .full, workspace: ws))
        check(f.contains("Never modify anything outside it") && f.contains("Unrestricted"), "full prompt points to Unrestricted")
    }

    let sem = DispatchSemaphore(value: 0)
    Task {
        let r = try! await ProcessRunner.run(URL(fileURLWithPath: "/bin/cat"), arguments: [], stdin: "hello")
        check(r.stdout == "hello" && r.status == 0, "process runner stdin/stdout")
        let lines = TextCollector()
        let r2 = try! await ProcessRunner.run(URL(fileURLWithPath: "/bin/cat"), arguments: [], stdin: "a\nb\nc", onLine: { lines.append("[\($0)]") })
        check(r2.stdout == "a\nb\nc" && lines.text == "[a][b][c]", "process runner streams lines")
        sem.signal()
    }
    sem.wait()

    test("font preferences round trip and CSS stacks") {
        let defaults = FontPreferences()
        check(defaults.documentFontCSS == FontPreferences.defaultCSSStack, "default document font stack")
        check(defaults.uiFontCSS == FontPreferences.defaultCSSStack, "default UI font stack")
        check(FontPreferences.cssFontFamily(for: FontPreferences.systemSerif).contains("ui-serif"), "serif stack")
        check(FontPreferences.cssFontFamily(for: FontPreferences.systemRounded).contains("ui-rounded"), "rounded stack")
        check(FontPreferences.cssFontFamily(for: FontPreferences.systemMonospace).contains("ui-monospace"), "monospace stack")
        let custom = FontPreferences(documentFont: "Charter", uiFont: "Helvetica \"Neue\"")
        let decoded = try JSONDecoder().decode(FontPreferences.self, from: JSONEncoder().encode(custom))
        check(decoded == custom, "font preferences round trip")
        check(custom.documentFontCSS.hasPrefix("\"Charter\","), "custom document font quoted")
        check(custom.uiFontCSS.hasPrefix("\"Helvetica \\\"Neue\\\"\","), "quotes escaped in CSS font family")
    }

    test("per-machine project folder store and migration") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-pf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("project-folders.json")
        let store = ProjectFolderStore(fileURL: storeURL)
        let docID = UUID()
        check(store.folder(for: docID) == nil, "empty initially")
        check(store.folder(for: docID, fallbackDocumentFolder: "/legacy/repo") == "/legacy/repo", "falls back to legacy document field")

        store.migrateIfNeeded(docID: docID, legacyFolder: "/legacy/repo")
        check(store.folder(for: docID) == "/legacy/repo", "migrates legacy folder into local store")

        // Reopen from disk to verify persistence.
        let reloaded = ProjectFolderStore(fileURL: storeURL)
        check(reloaded.folder(for: docID) == "/legacy/repo", "persisted across instances")

        reloaded.setFolder("/machine-b/repo", for: docID)
        check(reloaded.folder(for: docID, fallbackDocumentFolder: "/legacy/repo") == "/machine-b/repo", "local mapping overrides document field")

        reloaded.setFolder(nil, for: docID)
        check(reloaded.folder(for: docID) == nil, "clearing removes mapping")
    }

    test("file change watcher detects external atomic writes and ignores self writes") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("note.margins")
        let initial = Data("{\"v\":1}".utf8)
        try initial.write(to: file, options: .atomic)

        final class URLCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var urls: [URL] = []
            func append(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return urls.count }
        }

        let changedSem = DispatchSemaphore(value: 0)
        let collector = URLCollector()

        let watcher = FileChangeWatcher(debounceInterval: 0.05) { url in
            collector.append(url)
            changedSem.signal()
        }
        watcher.watch(file)
        defer { watcher.stop() }

        // Self-write should NOT trigger onExternalChange.
        let selfData = Data("{\"v\":2}".utf8)
        watcher.markSelfWrite(selfData)
        try selfData.write(to: file, options: .atomic)
        let selfWait = changedSem.wait(timeout: .now() + 0.2)
        check(selfWait == .timedOut, "self-write ignored by watcher")

        // External atomic write SHOULD trigger onExternalChange.
        let externalData = Data("{\"v\":3}".utf8)
        try externalData.write(to: file, options: .atomic)
        let extWait = changedSem.wait(timeout: .now() + 2.0)
        check(extWait == .success, "external atomic write detected")
        check(collector.count == 1, "exactly one external change notification")
    }

}
