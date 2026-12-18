import Foundation
@testable import MarginsCore

func runThemeAndSourcesTests() {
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
        check(prompt.contains("Default to editing the document") && prompt.contains("when in doubt"),
              "selection threads bias toward document edits when ambiguous")
        check(prompt.contains("Return document edits; a reply alone") && prompt.contains("use insertAfter"),
              "content requests require insertions rather than a sidebar-only answer")
        check(prompt.contains("keep it as a heading") && prompt.contains("nearby existing block in that section"),
              "selected headings can be expanded after their existing section content")
        check(prompt.contains("only when the author explicitly asks not to edit") && prompt.contains("Assessments become edits"),
              "reply-only is reserved for explicit no-edit requests; assessments become edits")
        check(!prompt.contains("If the message is a question, or asks for an explanation"),
              "no conflicting rule routes all explanations to replies")
        let workspace = URL(fileURLWithPath: "/tmp/margins-prompt-test")
        for policy in AgentToolPolicy.allCases {
            let system = PromptBuilder.system(tools: AgentContext(policy: policy, workspace: workspace))
            check(system.contains("document is your primary output") && system.contains("substantive content in edits[].html") &&
                  system.contains("When in doubt, prefer a tracked edit"),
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


    let bundledThemesDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/MarginsShared/Resources/Themes")

    test("theme JSON decode/encode round trip") {
        let theme = MarginsTheme.builtInDefault
        let decoded = try JSONDecoder().decode(MarginsTheme.self, from: JSONEncoder().encode(theme))
        check(decoded == theme, "full theme survives round trip")
        check(decoded.supportedSchemes == [.light, .dark] && decoded.modeBadge == nil, "dual-mode theme has no badge")
        let payload = theme.resolved(for: .dark).editorPayload
        check(payload.vars["--panel"] == "#22201D" && payload.vars["--thread-acc"] == "#E5A93B", "palette maps to editor CSS vars")
        check(payload.colorScheme == "dark" && payload.sheetStyle == "card" && payload.cornerRadius == 8, "chrome in editor payload")
    }

    test("partial palettes fall back to default tokens") {
        let json = ##"{"id":"p","name":"Partial","chrome":{"sheetStyle":"seamless","cornerRadius":99},"light":{"accent":"#123456","ink":"oops","bogus":"#FFFFFF"},"dark":{"sheetBg":"#000"}}"##
        let (theme, warnings) = try ThemeLoader.decode(Data(json.utf8))
        let light = theme.resolvedPalette(for: .light)
        check(light.isComplete, "resolved palette is complete")
        check(light["accent"] == "#123456", "own token wins")
        check(light["ink"] == MarginsTheme.builtInDefault.light?["ink"], "invalid hex falls back to default")
        check(light["bogus"] == nil, "unknown tokens are dropped")
        check(warnings.count == 1 && warnings[0].contains("ink"), "invalid hex is reported")
        check(theme.resolvedPalette(for: .dark)["sheetBg"] == "#000" && theme.resolvedPalette(for: .dark)["ink"] == "#EFECE6", "dark partial merges")
        check(theme.chrome.sheetStyle == .seamless && theme.chrome.cornerRadius == 24, "chrome decoded and clamped")
        let bare = try JSONDecoder().decode(ThemeChrome.self, from: Data("{}".utf8))
        check(bare == ThemeChrome(), "chrome defaults")
    }

    test("single-mode themes resolve the default counterpart") {
        let (dark, _) = try ThemeLoader.decode(Data(##"{"id":"d","name":"D","dark":{"ink":"#EEEEEE"}}"##.utf8))
        check(dark.supportedSchemes == [.dark] && dark.modeBadge == "Dark only", "dark-only detected")
        check(dark.resolvedPalette(for: .light) == MarginsTheme.builtInDefault.light, "light falls back to default light")
        let (light, _) = try ThemeLoader.decode(Data(##"{"id":"l","name":"L","light":{}}"##.utf8))
        check(light.modeBadge == "Light only", "light-only detected")
        check(AppearanceMode.system.resolve(systemScheme: .dark) == .dark && AppearanceMode.light.resolve(systemScheme: .dark) == .light, "appearance override")
    }

    test("hex validation and contrast") {
        check(ThemeColor.isValidHex("#abc") && ThemeColor.isValidHex("#A1B2C3") && ThemeColor.isValidHex("#A1B2C3FF"), "valid hex forms")
        check(!ThemeColor.isValidHex("A1B2C3") && !ThemeColor.isValidHex("#GGGGGG") && !ThemeColor.isValidHex("#12345"), "invalid hex forms")
        check(abs((ThemeColor.contrastRatio("#000000", "#FFFFFF") ?? 0) - 21) < 0.01, "black on white is 21:1")
    }

    test("malformed theme files are skipped during directory load") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-themes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{ not json".utf8).write(to: dir.appendingPathComponent("a-broken.json"))
        try Data(##"{"id":"","name":"x","light":{}}"##.utf8).write(to: dir.appendingPathComponent("b-noid.json"))
        try Data(##"{"id":"n","name":"No palettes"}"##.utf8).write(to: dir.appendingPathComponent("c-empty.json"))
        try Data(##"{"id":"ok","name":"Okay","dark":{"accent":"#FF0000"}}"##.utf8).write(to: dir.appendingPathComponent("d-ok.json"))
        try Data(##"{"id":"ok","name":"Dup","dark":{}}"##.utf8).write(to: dir.appendingPathComponent("e-dup.json"))
        try Data("ignored".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        var logs: [String] = []
        let themes = ThemeLoader.loadDirectory(dir) { logs.append($0) }
        check(themes.map(\.id) == ["ok"], "only the valid theme loads")
        check(logs.count == 4, "each bad file is logged")
        let merged = ThemeCatalog.merge(builtIn: [], user: themes + [MarginsTheme(id: MarginsTheme.defaultID, name: "Shadow", light: ThemePalette())])
        check(merged.map(\.id) == [MarginsTheme.defaultID, "ok"], "default is always present and cannot be shadowed")
        check(ThemeCatalog.theme(id: "missing", in: merged).id == MarginsTheme.defaultID, "unknown selection falls back to default")
    }

    test("theme font precedence") {
        let fonts = ThemeFonts(documentFont: FontPreferences.systemSerif, uiFont: "")
        let effective = FontPreferences(documentFont: "", uiFont: "").effective(with: fonts)
        check(effective.documentFont == FontPreferences.systemSerif && effective.uiFont == "", "theme suggestion applies when user has no choice")
        check(FontPreferences(documentFont: "Charter").effective(with: fonts).documentFont == "Charter", "explicit user font wins")
        check(FontPreferences().effective(with: nil) == FontPreferences(), "system default without theme")
        let sans = FontPreferences(documentFont: FontPreferences.systemSans).effective(with: fonts)
        check(sans.documentFont == FontPreferences.systemSans && sans.documentFontCSS == FontPreferences.defaultCSSStack, "explicit system sans overrides a serif theme")
        check(FontPreferences.source(user: "", theme: "Avenir") == .theme && FontPreferences.source(user: "X", theme: "Y") == .user, "font source")
    }

    test("bundled themes are complete, valid, and legible") {
        let ids = ["warm-editorial", "frosted-studio", "swiss-studio", "botanical-ink", "ink-slate"]
        var logs: [String] = []
        let themes = ThemeLoader.loadDirectory(bundledThemesDir) { logs.append($0) }
        check(Set(themes.map(\.id)) == Set(ids) && logs.isEmpty, "all five built-in themes load cleanly: \(logs)")
        for theme in themes {
            check(!theme.name.isEmpty && theme.author == "Margins", "\(theme.id) has name and author")
            for scheme in ThemeColorScheme.allCases {
                guard let palette = theme.palette(for: scheme) else { check(false, "\(theme.id) missing \(scheme)"); continue }
                check(palette.isComplete && palette.invalidTokens.isEmpty, "\(theme.id) \(scheme) palette complete and valid")
                let sheet = ThemeColor.contrastRatio(palette["ink"] ?? "", palette["sheetBg"] ?? "") ?? 0
                let rail = ThemeColor.contrastRatio(palette["ink"] ?? "", palette["railBg"] ?? "") ?? 0
                check(sheet >= 4.5 && rail >= 4.5, "\(theme.id) \(scheme) ink contrast \(sheet) / \(rail)")
                check(!palette.tokens.values.contains { $0.lowercased() == "#4f46e5" }, "\(theme.id) retires indigo")
            }
        }
        check(themes.first { $0.id == MarginsTheme.defaultID } == MarginsTheme.builtInDefault, "bundled default matches code default")
        check(themes.first { $0.id == "frosted-studio" }?.chrome.sidebarVibrancy == true, "frosted uses vibrancy")
        check(themes.first { $0.id == "swiss-studio" }?.chrome.sheetStyle == .seamless, "swiss is seamless")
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
        check(reloaded.recentFolders() == ["/machine-b/repo", "/legacy/repo"], "clearing document mapping preserves recents")
    }

    test("project folder store recent MRU, cap, clearing, and legacy JSON migration") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-pf-recent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Legacy flat [String: String] file migrates and seeds recents.
        let legacyURL = dir.appendingPathComponent("legacy-project-folders.json")
        let docA = UUID()
        let docB = UUID()
        let legacyJSON = try JSONEncoder().encode([
            docA.uuidString: "/tmp/work/alpha",
            docB.uuidString: "/tmp/work/beta",
        ])
        try legacyJSON.write(to: legacyURL, options: .atomic)

        let migrated = ProjectFolderStore(fileURL: legacyURL)
        check(migrated.folder(for: docA) == "/tmp/work/alpha", "legacy doc A preserved")
        check(migrated.folder(for: docB) == "/tmp/work/beta", "legacy doc B preserved")
        check(migrated.recentFolders() == ["/tmp/work/alpha", "/tmp/work/beta"], "legacy values seed unique recents")

        // MRU ordering, deduplication, and 10-item cap.
        let storeURL = dir.appendingPathComponent("project-folders.json")
        let store = ProjectFolderStore(fileURL: storeURL)
        var changeCount = 0
        let token = NotificationCenter.default.addObserver(
            forName: ProjectFolderStore.didChangeNotification, object: store, queue: nil
        ) { _ in changeCount += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        let docID = UUID()
        for i in 1...12 {
            store.setFolder("/repos/proj-\(i)", for: docID)
        }
        check(changeCount == 12, "didChangeNotification posted on each save")
        check(store.recentFolders().count == 10, "recent list capped at 10")
        check(store.recentFolders().first == "/repos/proj-12", "most recent folder at index 0")
        check(!store.recentFolders().contains("/repos/proj-1"), "oldest folders evicted beyond 10")

        // Re-selecting an existing folder moves it to index 0 without duplicating.
        store.setFolder("/repos/proj-5/", for: docID)
        check(store.recentFolders().count == 10, "re-selecting deduplicates standardized path")
        check(store.recentFolders().first == "/repos/proj-5", "re-selected folder promoted to index 0")

        // Removing one recent entry leaves others intact.
        store.removeRecentFolder("/repos/proj-12")
        check(!store.recentFolders().contains("/repos/proj-12"), "removeRecentFolder removes entry")
        check(store.recentFolders().count == 9, "removeRecentFolder reduces count by 1")

        // Clearing recents preserves document mappings and persists.
        store.clearRecentFolders()
        check(store.recentFolders().isEmpty, "clearRecentFolders empties recents")
        check(store.folder(for: docID) == "/repos/proj-5", "clearRecentFolders leaves document mappings intact")

        let reopened = ProjectFolderStore(fileURL: storeURL)
        check(reopened.recentFolders().isEmpty, "cleared recents persist across reload")
        check(reopened.folder(for: docID) == "/repos/proj-5", "document mapping persists after clearRecentFolders")

        // Missing directory filtering lazily prunes in memory and persists on next save.
        let realDir = dir.appendingPathComponent("real-repo")
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        let missingDir = dir.appendingPathComponent("deleted-repo")
        reopened.setFolder(missingDir.path, for: docID)
        reopened.setFolder(realDir.path, for: docID)
        check(reopened.existingRecentFolders() == [realDir.standardizedFileURL.path], "existingRecentFolders filters missing paths")
        reopened.setFolder(nil, for: docID)
        let afterPrune = ProjectFolderStore(fileURL: storeURL)
        check(afterPrune.recentFolders() == [realDir.standardizedFileURL.path], "pruned missing paths dropped on next save")

        // Display label disambiguation when folder names collide.
        let urls = [
            URL(fileURLWithPath: "/Users/dev/work/app"),
            URL(fileURLWithPath: "/Users/dev/personal/app"),
            URL(fileURLWithPath: "/Users/dev/margins"),
        ]
        check(ProjectFolderStore.displayLabel(for: urls[2], among: urls) == "margins", "unique name uses lastPathComponent")
        check(ProjectFolderStore.displayLabel(for: urls[0], among: urls).contains("/Users/dev/work/app"), "duplicate name includes path")
    }

    test("agent notification coordinator suppression, formatting, and unbundled safety") {
        final class MockDelivery: AgentNotificationDelivery {
            var isAvailable: Bool
            var authRequests = 0
            var delivered: [AgentNotificationPayload] = []
            var clearedURLs: [URL] = []

            init(isAvailable: Bool = true) { self.isAvailable = isAvailable }
            func requestAuthorization() { authRequests += 1 }
            func deliver(_ payload: AgentNotificationPayload) { delivered.append(payload) }
            func removeDelivered(forDocumentURL url: URL) { clearedURLs.append(url) }
        }

        let suiteName = "margins-notify-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let docURL = URL(fileURLWithPath: "/tmp/Notes.margins")
        let intentID = UUID()
        let threadID = UUID()

        // Unbundled environment is a safe no-op.
        let unbundledDelivery = MockDelivery(isAvailable: false)
        let unbundled = AgentNotificationCoordinator(delivery: unbundledDelivery, defaults: defaults)
        unbundled.requestAuthorizationIfNeeded()
        unbundled.notify(
            documentURL: docURL, step: 1, intentID: intentID,
            outcome: .completed(hasEdits: true, summary: "Tightened intro", slug: "tighten intro", reply: ""),
            isDocumentFocused: false
        )
        unbundled.clearNotifications(forDocumentURL: docURL)
        check(unbundledDelivery.authRequests == 0, "unbundled skips authorization")
        check(unbundledDelivery.delivered.isEmpty, "unbundled skips delivery")
        check(unbundledDelivery.clearedURLs.isEmpty, "unbundled skips clearing")

        // Bundled environment: lazy auth, focus suppression, cancellation suppression, and formatting.
        let delivery = MockDelivery(isAvailable: true)
        let coordinator = AgentNotificationCoordinator(delivery: delivery, defaults: defaults)
        coordinator.requestAuthorizationIfNeeded()
        coordinator.requestAuthorizationIfNeeded()
        check(delivery.authRequests == 1, "lazy authorization requested once")

        // Suppressed while document is focused (default onlyWhenInBackground = true).
        coordinator.notify(
            documentURL: docURL, step: 1, intentID: intentID,
            outcome: .completed(hasEdits: true, summary: "Tightened intro", slug: "tighten intro", reply: ""),
            isDocumentFocused: true
        )
        check(delivery.delivered.isEmpty, "suppressed while document is focused")

        // Suppressed when cancelled even if unfocused.
        coordinator.notify(
            documentURL: docURL, step: 1, intentID: intentID,
            outcome: .failed(error: "Stopped."), wasCancelled: true, isDocumentFocused: false
        )
        check(delivery.delivered.isEmpty, "suppressed on cancellation")

        // Delivered for edits when unfocused; uses summary and carries IDs.
        coordinator.notify(
            documentURL: docURL, step: 2, intentID: intentID, threadID: nil,
            outcome: .completed(hasEdits: true, summary: "Added rollout timeline", slug: "add timeline", reply: ""),
            isDocumentFocused: false
        )
        check(delivery.delivered.count == 1, "delivers edit notification when unfocused")
        check(delivery.delivered[0].title == "Notes", "title uses document name without extension")
        check(delivery.delivered[0].body == "Added rollout timeline", "edit notification body uses summary")
        check(delivery.delivered[0].playSound == true, "sound defaults to on")
        check(delivery.delivered[0].intentID == intentID, "payload preserves intentID")

        // Falls back to slug when summary is empty, and truncates long reply-only notifications.
        let longReply = String(repeating: "word ", count: 60)
        coordinator.notify(
            documentURL: docURL, step: 3, intentID: intentID, threadID: threadID,
            outcome: .completed(hasEdits: false, summary: "", slug: "reply slug", reply: longReply),
            isDocumentFocused: false
        )
        check(delivery.delivered.count == 2, "delivers reply-only notification")
        check(delivery.delivered[1].threadID == threadID, "payload preserves threadID")
        check(delivery.delivered[1].body.count <= 180 && delivery.delivered[1].body.hasSuffix("…"), "long reply truncated cleanly")

        // Failure notification includes failure indicator and error message.
        coordinator.notify(
            documentURL: docURL, step: 4, intentID: intentID,
            outcome: .failed(error: "Provider timed out"),
            isDocumentFocused: false
        )
        check(delivery.delivered.count == 3, "delivers failure notification")
        check(delivery.delivered[2].title == "Notes · Agent failed", "failure title includes indicator")
        check(delivery.delivered[2].body == "Provider timed out", "failure body uses error message")

        // Respects preferences: notify even when focused if onlyWhenInBackground = false, sound off, and master disable.
        defaults.set(false, forKey: AgentNotificationPreferences.onlyWhenInBackgroundKey)
        defaults.set(false, forKey: AgentNotificationPreferences.playSoundKey)
        coordinator.notify(
            documentURL: docURL, step: 5, intentID: intentID,
            outcome: .completed(hasEdits: true, summary: "", slug: "polish conclusion", reply: ""),
            isDocumentFocused: true
        )
        check(delivery.delivered.count == 4, "delivers while focused when background-only is off")
        check(delivery.delivered[3].body == "polish conclusion", "falls back to slug when summary is empty")
        check(delivery.delivered[3].playSound == false, "respects playSound preference")

        defaults.set(false, forKey: AgentNotificationPreferences.notifyOnFinishKey)
        coordinator.notify(
            documentURL: docURL, step: 6, intentID: intentID,
            outcome: .completed(hasEdits: true, summary: "Ignored", slug: "ignored", reply: ""),
            isDocumentFocused: false
        )
        check(delivery.delivered.count == 4, "master toggle suppresses notifications")

        coordinator.clearNotifications(forDocumentURL: docURL)
        check(delivery.clearedURLs == [docURL], "clearNotifications forwards document URL")
    }

}
