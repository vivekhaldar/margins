import Foundation
@testable import MarginsCore

func runCoreTests() {
    test("agent target persistence and fallback") {
        let first = ProviderConfig(kind: .copilot)
        var preferred = ProviderConfig(kind: .codex)
        for target in [AgentTarget.local(preferred.id), .cloud(.amp), .cloud(.copilot)] {
            let data = try JSONEncoder().encode(target)
            check(try JSONDecoder().decode(AgentTarget.self, from: data) == target, "agent target round-trips")
        }
        check(AgentTarget.localFallback(preferred: preferred.id, providers: [first, preferred]) == preferred.id,
              "keep the remembered enabled provider")
        preferred.enabled = false
        check(AgentTarget.localFallback(preferred: preferred.id, providers: [preferred, first]) == first.id,
              "skip a disabled provider even if it is first")
        check(AgentTarget.localFallback(preferred: preferred.id, providers: [first]) == first.id,
              "fall back when the remembered provider is removed")
        check(AgentTarget.localFallback(preferred: preferred.id, providers: [preferred]) == nil,
              "no disabled provider is returned as usable")
    }

    test("toggle agent targets and disable active cloud backend") {
        let providerID = UUID()
        let local = AgentTarget.local(providerID)
        let cloud = AgentTarget.cloud(.amp)
        let all = Set(CloudBackend.allCases)
        check(local.toggled(lastLocal: providerID, lastCloud: .amp, enabledCloud: all) == cloud,
              "switch to the remembered cloud backend")
        check(cloud.toggled(lastLocal: providerID, lastCloud: .amp, enabledCloud: all) == local,
              "switch back to the remembered local provider")
        check(local.toggled(lastLocal: providerID, lastCloud: .amp, enabledCloud: [.copilot]) == .cloud(.copilot),
              "fall back to an enabled backend if the last cloud choice is disabled")
        check(local.toggled(lastLocal: providerID, lastCloud: .amp, enabledCloud: []) == local,
              "stay local when no cloud backend is enabled")
        check(cloud.resolvingDisabledCloud(lastLocal: providerID, enabledCloud: [.copilot]) == local,
              "disabling the active cloud backend falls back to local, not another cloud agent")
        check(cloud.resolvingDisabledCloud(lastLocal: providerID, enabledCloud: [.amp]) == cloud,
              "disabling a different backend leaves the active cloud agent alone")
        let copilot = AgentTarget.cloud(.copilot)
        check(copilot.cloudBackendForSubmission(continuingAmpThread: true, enabledCloud: all) == .amp,
              "an Amp follow-up stays on Amp when another cloud backend is selected")
        check(copilot.cloudBackendForSubmission(continuingAmpThread: true, enabledCloud: [.copilot]) == nil,
              "a disabled Amp thread is neither submitted to Amp nor rerouted to Copilot")
        check(copilot.cloudBackendForSubmission(continuingAmpThread: false, enabledCloud: [.copilot]) == .copilot,
              "disabling Amp does not block ordinary Copilot requests")
    }

    test("open window session round trip and restoration") {
        let first = URL(fileURLWithPath: "/documents/first.margins")
        let second = URL(fileURLWithPath: "/documents/second.margins")
        let missing = URL(fileURLWithPath: "/documents/missing.margins")
        let session = WindowSession(windows: [
            .init(url: first, frame: "{{10, 20}, {1280, 820}}"),
            .init(url: second, frame: "{{50, 60}, {1000, 700}}", miniaturized: true)
        ], activeURL: first)
        let decoded = try JSONDecoder().decode(WindowSession.self, from: JSONEncoder().encode(session))
        check(decoded == session, "all document paths, geometry, minimized state and focus survive relaunch")
        check(decoded.restorable { _ in true } == session, "restore every valid window in order")
        let filtered = WindowSession(windows: session.windows + [
            .init(url: missing, frame: ""),
            .init(url: first.deletingLastPathComponent().appendingPathComponent("./first.margins"), frame: "duplicate"),
            .init(url: URL(string: "https://example.com/document")!, frame: "")
        ], activeURL: missing).restorable { $0 != missing }
        check(filtered.windows == session.windows, "skip missing documents, non-files and duplicate paths")
        check(filtered.activeURL == nil, "unavailable active document does not block restoration")
        let closed = WindowSession(windows: [session.windows[1]], activeURL: second)
        check(closed.restorable { _ in true }.windows.map(\.url) == [second], "closed document stays closed")
        check(WindowSession().restorable { _ in true }.windows.isEmpty, "explicit empty session remains empty")
        check((try? JSONDecoder().decode(WindowSession.self, from: Data("invalid".utf8))) == nil,
              "invalid session data can fall back safely")
    }

    test("parse bare JSON") {
        let p = try EditPlanParser.parse(#"{"slug":"tighten intro","summary":"s","notes":[],"edits":[{"op":"replace","blockId":"b1","html":"<p>x</p>"}]}"#)
        check(p.slug == "tighten intro", "slug")
        check(p.edits == [EditOp(op: .replace, blockId: "b1", html: "<p>x</p>")], "edits")
    }

    test("parse fenced JSON with prose") {
        let text = "Sure! Here you go:\n```json\n{\"edits\":[{\"op\":\"delete\",\"blockId\":\"b2\"}]}\n```\nLet me know."
        let p = try EditPlanParser.parse(text)
        check(p.edits.first?.op == .delete, "delete op")
        check(p.edits.first?.html == "", "missing html defaults to empty")
        check(p.notes.isEmpty && p.slug.isEmpty, "optional fields default")
    }

    test("parse JSON embedded in prose with braces in strings") {
        let text = #"Plan: {"slug":"a","summary":"uses {braces}","notes":["q?"],"edits":[{"op":"insertAfter","blockId":"^","html":"<h1>T</h1>"}]} done"#
        let p = try EditPlanParser.parse(text)
        check(p.summary == "uses {braces}", "string braces")
        check(p.edits.first?.blockId == "^", "start anchor")
    }

    test("parse rejects non-JSON") {
        check((try? EditPlanParser.parse("I can't help with that")) == nil, "should throw")
    }

    test("schema is valid JSON and strict") {
        let o = EditPlanSchema.object
        check(o["additionalProperties"] as? Bool == false, "strict")
        check((o["required"] as? [String])?.count == 5, "required fields")
    }

    test("prompt builder") {
        let s = PromptBuilder.editPrompt(blocks: [Block(id: "b1", html: "<p>a</p>"), Block(id: "b2", html: "<p>b</p>", pending: true)],
                                         instruction: "shorter", focus: ["b2"])
        check(s.contains("[b1] <p>a</p>"), "block 1")
        check(s.contains("[b2] (pending suggestion)"), "pending marker")
        check(s.contains("selected blocks [b2]"), "focus")
        check(PromptBuilder.editPrompt(blocks: [], instruction: "x").contains("(empty)"), "empty doc")
        let r = PromptBuilder.refinePrompt(blocks: [], blockId: "b9", original: "", proposed: "<p>n</p>", originalInstruction: "add", refinement: "shorter")
        check(r.contains("blockId \"b9\"") && r.contains("this was an insertion"), "refine prompt")
    }

    test("paragraph prompt places its answer where it fits") {
        let blocks = [Block(id: "b1", html: "<h1>Context</h1>"),
                      Block(id: "b2", html: "<p>Why does this matter?</p>")]
        let prompt = PromptBuilder.paragraphPrompt(blocks: blocks, blockId: "b2", instruction: "Why does this matter?")
        check(prompt.contains("[b1] <h1>Context</h1>"), "paragraph answer receives surrounding context")
        check(prompt.contains("insertAfter on that section's last block"), "answer may go under an existing section")
        check(prompt.contains("delete block \"b2\""), "prompt block is deleted after placement")
        check(prompt.contains("replace on blockId \"b2\""), "in-place replacement remains allowed")
        check(!prompt.contains("prompt's location"), "project work is not pinned to the prompt")
        check(prompt.contains("reply alone does not fulfill"), "questions still require document edits")
        check(prompt.contains("do not delete that block"), "nested prompts preserve their container")
        check(prompt.contains("ROUGH PROMPT\nWhy does this matter?"), "rough instruction retained")
        let ordinary = PromptBuilder.editPrompt(blocks: blocks, instruction: "Why does this matter?")
        check(!ordinary.contains("ROUGH PROMPT"), "ordinary submissions keep their behavior")
    }

    test("document round trip and title") {
        var d = MarginsDocument()
        check(d.title == "Untitled", "untitled")
        d.snapshot(html: "<h1 data-bid=\"b1\">Rate <em>Limits</em></h1><p>x</p>", slug: "first draft", author: .agent)
        d.intents.append(Intent(step: 1, text: "write it", status: .pending))
        check(d.title == "Rate Limits", "title from h1")
        check(MarginsDocument(html: "<h2 data-bid=\"b1\">Section <em>Two</em></h2><p>x</p>").title == "Section Two", "title from leading h2")
        check(MarginsDocument(html: "<p>Intro</p><h3>Subheading</h3><h1>Later H1</h1>").title == "Subheading", "title uses first heading regardless of level")
        check(MarginsDocument(html: "<h1><br></h1><h2>Fallback Title</h2>").title == "Fallback Title", "skip empty heading to first non-empty heading")
        check(MarginsDocument(html: "<p>Body only</p>").title == "Untitled", "no heading stays untitled")
        check(d.versions.count == 1 && d.versions[0].number == 1, "version numbering")
        d.snapshot(html: d.html + "<p>y</p>", slug: "edited", author: .you)
        check(d.versions.last?.number == 2, "v2")
        let back = try MarginsDocument.decode(try d.encoded())
        check(back.html == d.html && back.versions.map(\.slug) == d.versions.map(\.slug) && back.intents.map(\.id) == d.intents.map(\.id), "round trip")
    }

    test("annotation storage, history, and legacy documents") {
        var document = MarginsDocument(html: "<p data-bid=\"b1\">A 🧭 mixed passage</p>")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let intent = Intent(step: 1, text: "Explain the passage", createdAt: date, provider: "Test provider")
        document.intents = [intent]
        let run = AnnotationRun(intentId: intent.id, step: 1, provider: "Test provider", model: "test-model", createdAt: date,
                                instruction: intent.text, summary: "Added an explanation", status: "done")
        document.annotationRuns = [run]
        let annotations = DocumentAnnotations(fields: [
            "schema": .number(1), "revision": .number(7),
            "spans": .array([.object(["blockId": .string("b1"), "start": .number(2), "end": .number(4),
                                      "origin": .string("agent"), "runId": .string(run.id.uuidString.lowercased())])]),
            "comments": .array([.object(["id": .string("local-comment"), "body": .string("Private editorial note"),
                                         "resolved": .bool(false), "detached": .bool(false), "extra": .null])]),
            "futureField": .object(["retainUnknown": .bool(true)])
        ])
        document.annotations = annotations
        document.snapshot(html: document.html, slug: "explained", author: .agent, at: date)
        document.annotations.fields["revision"] = .number(8)
        document.snapshot(html: document.html + "<p>Later revision</p>", slug: "revised", author: .you, at: date)
        let decoded = try MarginsDocument.decode(try document.encoded())
        check(decoded == document, "annotation document and both version snapshots round trip without losing unknown fields")
        check(decoded.annotations.revision == 8, "live annotation revision persists")
        check(decoded.annotations.fields["futureField"] == .object(["retainUnknown": .bool(true)]), "unknown annotation fields survive")
        check(decoded.versions[0].annotations.fields.isEmpty && decoded.versions[0].annotationRuns.isEmpty,
              "new version snapshots do not duplicate document annotations or runs")
        check(decoded.annotationRuns == [run], "document keeps provider, model and stable run identity")
        var legacy = try JSONSerialization.jsonObject(with: document.encoded()) as! [String: Any]
        legacy["format"] = 1
        legacy.removeValue(forKey: "annotations"); legacy.removeValue(forKey: "annotationRuns")
        legacy["versions"] = (legacy["versions"] as! [[String: Any]]).map { v in
            var old = v; old.removeValue(forKey: "annotations"); old.removeValue(forKey: "annotationRuns"); return old
        }
        let old = try MarginsDocument.decode(try JSONSerialization.data(withJSONObject: legacy))
        check(old.annotations.fields.isEmpty && old.annotationRuns.isEmpty, "old files open without invented provenance")
        check(old.versions.allSatisfy { $0.annotations.fields.isEmpty && $0.annotationRuns.isEmpty }, "legacy versions open with empty annotation state")
        let blocks = [Block(id: "b1", html: "<p>A mixed passage</p>")]
        let prompt = PromptBuilder.editPrompt(blocks: blocks, instruction: "Tighten")
        check(!prompt.contains("Private editorial note") && !prompt.contains(run.id.uuidString), "ordinary prompts contain prose without local annotation metadata")
    }

    test("document compaction strips bloated version snapshots, duplicate runs, and coalesces spans") {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let intent = Intent(step: 1, text: "Edit", createdAt: date, provider: "Test")
        let liveRun = AnnotationRun(intentId: intent.id, step: 1, provider: "Test", model: "m1", createdAt: date,
                                    instruction: "Edit", status: "done")
        let historyOnlyRun = AnnotationRun(intentId: intent.id, step: 2, provider: "Test", model: "m1", createdAt: date,
                                           instruction: "Older", status: "done")
        let embeddedRun = AnnotationRun(intentId: intent.id, step: 3, provider: "Test", model: "m1", createdAt: date,
                                        instruction: "Pasted", status: "done")
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let embeddedRunValue = try JSONDecoder().decode(AnnotationValue.self, from: try enc.encode(embeddedRun))
        let duplicateRunValue = try JSONDecoder().decode(AnnotationValue.self, from: try enc.encode(liveRun))

        let fragmentedSpans: [AnnotationValue] = [
            .object(["id": .string("s1"), "blockId": .string("b1"), "start": .number(0), "end": .number(1), "origin": .string("uncertain")]),
            .object(["id": .string("s2"), "blockId": .string("b1"), "start": .number(1), "end": .number(2), "origin": .string("uncertain"), "runId": .null]),
            .object(["id": .string("s3"), "blockId": .string("b1"), "start": .number(2), "end": .number(5), "origin": .string("uncertain"), "runId": .string("")]),
            .object(["id": .string("s4"), "blockId": .string("b1"), "start": .number(5), "end": .number(10), "origin": .string("agent"), "runId": .string(liveRun.id.uuidString)]),
            .object(["id": .string("s5"), "blockId": .string("b1"), "start": .number(8), "end": .number(14), "origin": .string("agent"), "runId": .string(liveRun.id.uuidString)]),
            .object(["id": .string("s6"), "blockId": .string("b2"), "start": .number(0), "end": .number(4), "origin": .string("author")]),
            .object(["customFutureSpan": .bool(true)])
        ]
        let bloatedAnnotations = DocumentAnnotations(fields: [
            "schema": .number(1),
            "revision": .number(12),
            "spans": .array(fragmentedSpans),
            "runs": .array([duplicateRunValue, embeddedRunValue])
        ])

        var doc = MarginsDocument(html: "<p data-bid=\"b1\">Hello world!!!</p><p data-bid=\"b2\">Test</p>")
        doc.intents = [intent]
        doc.annotationRuns = [liveRun]
        doc.annotations = bloatedAnnotations
        doc.versions = [
            Version(number: 1, html: "<p>v1</p>", slug: "v1", author: .agent, detail: "", createdAt: date,
                    annotations: bloatedAnnotations, annotationRuns: [liveRun, historyOnlyRun]),
            Version(number: 2, html: "<p>v2</p>", slug: "v2", author: .you, detail: "", createdAt: date,
                    annotations: bloatedAnnotations, annotationRuns: [liveRun])
        ]

        check(doc.compact(), "first compaction reports changes")
        check(!doc.compact(), "second compaction is a no-op")
        check(doc.versions.allSatisfy { $0.annotations.fields.isEmpty && $0.annotationRuns.isEmpty },
              "historical versions no longer carry duplicated annotations or runs")
        let runIDs = Set(doc.annotationRuns.map(\.id))
        check(runIDs == Set([liveRun.id, historyOnlyRun.id, embeddedRun.id]) && doc.annotationRuns.count == 3,
              "compaction preserves unseen runs from versions and annotations.runs without duplicates")
        check(doc.annotations.fields["runs"] == nil, "annotations.runs removed after compaction")
        if case .array(let spans) = doc.annotations.fields["spans"] {
            check(spans.count == 4, "7 spans (3 uncertain + 2 overlapping agent + 1 b2 + 1 passthrough) coalesce to 4")
            if case .object(let first) = spans[0], case .object(let second) = spans[1] {
                check(first["start"] == .number(0) && first["end"] == .number(5) && first["origin"] == .string("uncertain"),
                      "adjacent uncertain micro-spans merge into [0, 5)")
                check(second["start"] == .number(5) && second["end"] == .number(14) && second["origin"] == .string("agent"),
                      "overlapping identical-run agent spans merge into [5, 14)")
            } else {
                check(false, "expected span objects")
            }
        } else {
            check(false, "expected compacted spans array")
        }

        let encoded = try doc.encoded()
        let json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        let versions = json["versions"] as! [[String: Any]]
        check(versions.allSatisfy { $0["annotations"] == nil && $0["annotationRuns"] == nil },
              "empty version annotations and annotationRuns are omitted from serialized JSON")
    }

    test("compact JSON encoding activates for large documents and preserves round-trip") {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        var small = MarginsDocument(html: "<p>Short doc</p>")
        small.snapshot(html: small.html, slug: "init", author: .you, at: date)
        check(!small.prefersCompactEncoding, "small document uses pretty encoding")
        let smallText = String(decoding: try small.encoded(), as: UTF8.self)
        check(smallText.contains("\n  "), "small document JSON is pretty-printed")

        var large = MarginsDocument(html: "<p>" + String(repeating: "a", count: MarginsDocument.compactEncodingThreshold) + "</p>")
        large.snapshot(html: large.html, slug: "big", author: .you, at: date)
        check(large.prefersCompactEncoding, "large document switches to compact encoding")
        let largeData = try large.encoded()
        let largeText = String(decoding: largeData, as: UTF8.self)
        check(!largeText.contains("\n  "), "large document JSON omits pretty-print indentation")
        check(try large.encoded() == largeData, "compact encoding stays deterministic for sync hashing")
        let roundTrip = try MarginsDocument.decode(largeData)
        check(roundTrip == large, "compactly encoded large document decodes identically")
    }

    test("reasoning effort settings and Codex overrides") {
        let config = ProviderConfig(kind: .codex, model: "gpt-6.1-sol", reasoningEffort: .high)
        let encoded = try JSONEncoder().encode(config)
        check(try JSONDecoder().decode(ProviderConfig.self, from: encoded) == config, "effort survives saved provider settings")
        var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        legacy.removeValue(forKey: "reasoningEffort")
        let old = try JSONDecoder().decode(ProviderConfig.self, from: JSONSerialization.data(withJSONObject: legacy))
        check(old.reasoningEffort == nil && old.model == config.model && old.id == config.id,
              "old provider settings retain model and identity with default effort")
        check(CodexExecProvider.effortArguments(nil).isEmpty, "default does not override Codex configuration")
        for effort in ReasoningEffort.allCases {
            let request = GenerationRequest(system: "s", prompt: "p", reasoningEffort: effort)
            check(CodexExecProvider.effortArguments(request.reasoningEffort) == ["-c", "model_reasoning_effort=\"\(effort.rawValue)\""],
                  "selected \(effort.rawValue) is passed as a TOML CLI override")
        }
    }

    test("codex JSONL extraction") {
        let jsonl = """
        {"type":"thread.started","thread_id":"x"}
        {"type":"item.completed","item":{"id":"0","type":"reasoning","text":"thinking"}}
        {"type":"item.completed","item":{"id":"1","type":"agent_message","text":"{\\"edits\\":[]}"}}
        {"type":"turn.completed","usage":{}}
        """
        check(CodexExecProvider.lastAgentMessage(jsonl: jsonl) == #"{"edits":[]}"#, "agent message")
        check(CodexExecProvider.firstError(jsonl: #"{"type":"error","message":"boom"}"#) == "boom", "error")
    }

    test("claude output extraction") {
        let structured = #"{"type":"result","is_error":false,"result":"","structured_output":{"edits":[]}}"#
        check(try ClaudeCodeProvider.extract(stdout: structured, status: 0, stderr: "") == #"{"edits":[]}"#, "structured_output")
        let plain = #"{"type":"result","is_error":false,"result":"{\"edits\":[]}"}"#
        check(try ClaudeCodeProvider.extract(stdout: plain, status: 0, stderr: "") == #"{"edits":[]}"#, "result string")
        let err = #"{"type":"result","is_error":true,"result":"Failed to authenticate"}"#
        check((try? ClaudeCodeProvider.extract(stdout: err, status: 0, stderr: "")) == nil, "auth error throws")
    }

    test("markdown export") {
        let md = MarkdownExporter.markdown(fromHTML: """
        <h1 data-bid="b1" class="">Design Note: A &amp; B</h1><p data-bid="b2">Use <strong>Redis</strong>, <em>not</em> <code>memcached</code>; see <a href="https://x.dev">docs</a>. snake_case 2*3</p>\
        <ul data-bid="b3"><li>one</li><li>two<ul><li>nested</li></ul></li></ul><ol><li>first</li><li>second</li></ol>\
        <div class="chg" data-cid="c1" data-kind="replace"><del contenteditable="false"><p>Old accepted text.</p></del><ins><p>Proposed text.</p></ins><span class="tools" contenteditable="false"><button>✓</button></span></div>\
        <div class="chg" data-kind="insert"><del contenteditable="false"></del><ins><p>Pending insertion.</p></ins></div>\
        <pre><code>let x = 1</code></pre><blockquote><p>Quoted</p></blockquote><table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table><p>line<br>break</p>
        """)
        check(md.hasPrefix("# Design Note: A & B\n\n"), "heading + entity")
        check(md.contains("Use **Redis**, *not* `memcached`; see [docs](https://x.dev). snake_case 2\\*3"), "inline formatting")
        check(md.contains("- one\n- two\n  - nested"), "nested list")
        check(md.contains("1. first\n2. second"), "ordered list")
        check(md.contains("Old accepted text.") && !md.contains("Proposed text.") && !md.contains("Pending insertion."), "pending changes export accepted text")
        check(!md.contains("✓"), "change chrome stripped")
        check(md.contains("```\nlet x = 1\n```") && md.contains("> Quoted"), "code block + quote")
        check(md.contains("| A | B |\n| --- | --- |\n| 1 | 2 |"), "table")
        check(md.contains("line  \nbreak"), "line break")
    }

    test("checklist markdown export") {
        let md = MarkdownExporter.markdown(fromHTML: """
        <ul data-task><li><input type="checkbox">Todo</li><li><input type="checkbox" checked>Done<ul><li>Detail</li></ul></li></ul>
        """)
        check(md.contains("- [ ] Todo"), "unchecked task")
        check(md.contains("- [x] Done\n      - Detail"), "checked task with nested list")
    }

    test("assets") {
        var doc = MarginsDocument()
        let svg = #"<svg viewBox="0 0 10 10" width="100"><title>Flow</title><rect width="5" height="5"/></svg>"#
        let html = doc.internalizeImages("<figure>\(svg)<figcaption>Cap</figcaption></figure><p><img src=\"data:image/png;base64,iVBORw0KGgo=\" alt=\"x\"></p>")
        check(!html.contains("<svg") && !html.contains("data:"), "inline svg + data uri moved out")
        check(doc.assets.count == 2, "two assets stored")
        check(html.contains("alt=\"Flow\"") && html.contains(".svg\""), "svg alt from <title>, .svg url")
        let ids = MarginsDocument.assetIDs(in: html)
        check(ids.count == 2 && ids.allSatisfy { doc.assets[$0] != nil }, "ids resolve")
        let svgID = ids.first { doc.assets[$0]?.mime == "image/svg+xml" }!
        check(String(data: doc.assets[svgID]!.data, encoding: .utf8)!.contains("xmlns=\"http://www.w3.org/2000/svg\""), "xmlns added")
        let again = doc.internalizeImages(svg)
        check(doc.assets.count == 2 && MarginsDocument.assetIDs(in: again) == [svgID], "content-addressed dedupe")
        let expanded = doc.expandSVGForPrompt(html)
        check(expanded.contains("<rect") && !expanded.contains(".svg\"") && expanded.contains(".png\""), "svg expanded for prompt, png kept")
        check(doc.inliningAssets(html).contains("data:image/svg+xml;base64,"), "export inlines assets")
        doc.snapshot(html: html, slug: "x", author: .agent)
        doc.snapshot(html: "<p>no images</p>", slug: "y", author: .you)
        doc.addAsset(Data("orphan".utf8), mime: "image/png")
        doc.pruneAssets()
        check(doc.assets.count == 2, "prune keeps history-referenced, drops orphans")
        let round = try MarginsDocument.decode(try doc.encoded())
        check(round.assets == doc.assets, "assets round-trip")
        let legacy = try MarginsDocument.decode(Data(#"{"format":1,"html":"","intents":[],"versions":[],"nextStep":1}"#.utf8))
        check(legacy.assets.isEmpty, "old files without assets decode")
        let md = MarkdownExporter.markdown(fromHTML: html) { src in
            MarginsDocument.assetID(fromSrc: src).map { "T.assets/\($0).svg" } ?? src
        }
        check(md.contains("![Flow](T.assets/") && md.contains("*Cap*"), "markdown image + caption")
    }

    test("binary locator") {
        check(BinaryLocator.locate("sh") != nil, "finds sh")
        check(BinaryLocator.locate("definitely-not-a-binary-xyz") == nil, "missing")
        check(BinaryLocator.locate("x", override: "/bin/sh")?.path == "/bin/sh", "override")

        // GUI launch inherits only minimal system PATH: login shell PATH and ~/bin come before /usr/bin.
        let guiEnv = BinaryLocator.childEnvironment(
            base: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/Users/test", "CUSTOM": "1"],
            loginShellDirectories: ["/Users/test/bin", "/Users/test/.nvm/versions/node/v22/bin", "/usr/bin", "/bin"],
            home: "/Users/test",
            extraDirectories: ["/Users/test/custom/bin"]
        )
        let guiDirs = BinaryLocator.splitPath(guiEnv["PATH"])
        check(guiEnv["CUSTOM"] == "1", "preserves inherited env vars")
        check(guiDirs.first == "/Users/test/bin", "login shell PATH precedes minimal GUI PATH")
        check(guiDirs.contains("/Users/test/.nvm/versions/node/v22/bin"), "includes login shell node dir")
        check(guiDirs.contains("/Users/test/custom/bin"), "includes executable parent dir")
        check(guiDirs.firstIndex(of: "/Users/test/bin")! < guiDirs.firstIndex(of: "/usr/bin")!, "~/bin precedes /usr/bin")
        check(Set(guiDirs).count == guiDirs.count, "deduplicates PATH entries")

        // Even if login shell PATH is empty, ~/bin and common dirs still precede minimal GUI /usr/bin.
        let fallbackDirs = BinaryLocator.mergedSearchDirectories(
            inheritedPath: "/usr/bin:/bin:/usr/sbin:/sbin",
            loginShellDirectories: [],
            home: "/Users/test"
        )
        check(fallbackDirs.first == "/Users/test/bin", "fallback includes ~/bin first on minimal GUI PATH")
        check(fallbackDirs.contains("/Users/test/.local/bin") && fallbackDirs.contains("/opt/homebrew/bin"), "includes standard fallbacks")
        check(fallbackDirs.firstIndex(of: "/Users/test/bin")! < fallbackDirs.firstIndex(of: "/usr/bin")!, "fallback ~/bin precedes /usr/bin")

        // Rich caller PATH keeps caller precedence while appending login shell and fallback dirs.
        let cliDirs = BinaryLocator.mergedSearchDirectories(
            inheritedPath: "/override/bin:/usr/bin:/bin",
            loginShellDirectories: ["/Users/test/bin", "/usr/bin"],
            home: "/Users/test"
        )
        check(cliDirs.first == "/override/bin", "custom inherited PATH keeps precedence")
        check(cliDirs.contains("/Users/test/bin"), "merges login shell dirs into custom PATH")
        check(Set(cliDirs).count == cliDirs.count, "deduplicates merged CLI PATH")

        // Marker extraction isolates PATH from noisy shell profiles and preserves spaces.
        let noisy = "Welcome to zsh!\n__START__/Users/test/My Apps/bin:/Users/test/bin:/usr/bin\n__END__\nbye\n"
        check(BinaryLocator.extractMarkedOutput(noisy, startMarker: "__START__", endMarker: "__END__") == "/Users/test/My Apps/bin:/Users/test/bin:/usr/bin",
              "isolates PATH from profile noise")
        check(BinaryLocator.extractMarkedOutput("no markers here", startMarker: "__START__", endMarker: "__END__") == nil,
              "missing markers return nil")

        // Shell selection honors executable supported $SHELL and falls back to /bin/zsh.
        check(BinaryLocator.loginShellURL(environment: ["SHELL": "/opt/homebrew/bin/bash"], isExecutable: { _ in true }).path == "/opt/homebrew/bin/bash",
              "uses supported executable $SHELL")
        check(BinaryLocator.loginShellURL(environment: ["SHELL": "/opt/homebrew/bin/fish"], isExecutable: { _ in true }).path == "/opt/homebrew/bin/fish",
              "supports fish $SHELL")
        check(BinaryLocator.loginShellURL(environment: ["SHELL": "/sbin/nologin"], isExecutable: { _ in true }).path == "/bin/zsh",
              "falls back to /bin/zsh for unsupported shell")
        check(BinaryLocator.loginShellURL(environment: ["SHELL": "/no/such/zsh"], isExecutable: { _ in false }).path == "/bin/zsh",
              "falls back to /bin/zsh for non-executable shell")
        check(BinaryLocator.loginShellURL(environment: [:], isExecutable: { _ in true }).path == "/bin/zsh",
              "falls back to /bin/zsh when $SHELL is unset")
        check(BinaryLocator.loginShellPathCommand(for: URL(fileURLWithPath: "/opt/homebrew/bin/fish"), startMarker: "S", endMarker: "E").contains("/usr/bin/printenv PATH"),
              "fish uses printenv PATH for colon-separated output")

        // Shell execution captures marked output amid noise and times out cleanly on hangs.
        let noisyRun = BinaryLocator.runShellCommand(
            shell: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo banner; printf '%s%s%s' '__S__' '/custom/bin:/usr/bin' '__E__'; echo footer"],
            timeout: 2.0
        )
        check(noisyRun.flatMap { BinaryLocator.extractMarkedOutput($0, startMarker: "__S__", endMarker: "__E__") } == "/custom/bin:/usr/bin",
              "shell command extracts marked PATH amid stdout noise")
        let timedOut = BinaryLocator.runShellCommand(shell: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exec sleep 5"], timeout: 0.2)
        check(timedOut == nil, "shell command times out cleanly")

        // Live childEnvironment always includes ~/bin and standard system dirs.
        let liveHome = FileManager.default.homeDirectoryForCurrentUser.path
        let liveDirs = BinaryLocator.splitPath(BinaryLocator.childEnvironment["PATH"])
        check(liveDirs.contains("\(liveHome)/bin") && liveDirs.contains("/usr/bin") && liveDirs.contains("/bin"),
              "live childEnvironment includes ~/bin and system dirs")
    }

    test("agent policy auto-decisions") {
        let ws = URL(fileURLWithPath: "/tmp")
        let research = AgentContext(policy: .research, workspace: ws)
        check(research.autoDecision(for: .fetch) == .allowOnce, "research allows fetch")
        check(research.autoDecision(for: .read) == .allowOnce, "research allows read")
        check(research.autoDecision(for: .execute) == nil, "research asks for execute")
        check(research.autoDecision(for: .edit) == nil, "research asks for edit")
        check(AgentContext(policy: .full, workspace: ws).autoDecision(for: .execute) == .allowAlways, "full allows execute")
        check(AgentContext(policy: .off, workspace: ws).autoDecision(for: .fetch) == .deny, "off denies")
        check(GenerationRequest(system: "", prompt: "", agent: AgentContext(policy: .off, workspace: ws)).tools == nil, "off → no tools")
        check(GenerationRequest(system: "", prompt: "", agent: research).tools != nil, "research → tools")
    }

    test("tool-aware system prompt") {
        let ws = URL(fileURLWithPath: "/tmp/ws-xyz")
        check(PromptBuilder.system.contains("never use tools"), "one-shot forbids tools")
        let s = PromptBuilder.system(tools: AgentContext(policy: .full, workspace: ws))
        check(!s.contains("never use tools") && s.contains("/tmp/ws-xyz") && s.contains("run shell commands"), "full prompt")
        check(s.contains("FINAL message must be exactly one JSON object") && s.contains(EditPlanSchema.json), "schema kept")
        check(PromptBuilder.system(tools: AgentContext(policy: .research, workspace: ws)).contains("need the author's approval"), "research prompt")
    }

    test("ACP permission outcome mapping") {
        let opts: [[String: Any]] = [["optionId": "a1", "kind": "allow_once"], ["optionId": "a2", "kind": "allow_always"],
                                     ["optionId": "r1", "kind": "reject_once"]]
        check(ACPProvider.outcome(.allowOnce, options: opts)["optionId"] as? String == "a1", "allow once")
        check(ACPProvider.outcome(.allowAlways, options: opts)["optionId"] as? String == "a2", "allow always")
        check(ACPProvider.outcome(.deny, options: opts)["optionId"] as? String == "r1", "deny")
        check(ACPProvider.outcome(.deny, options: [])["outcome"] as? String == "cancelled", "no options → cancelled")
        let step = ACPProvider.step(from: ["toolCallId": "t1", "kind": "fetch", "title": "Fetching x", "status": "pending",
                                           "rawInput": ["url": "https://x.dev"]], denied: TextCollector())
        check(step == AgentStep(id: "t1", kind: .fetch, title: "Fetching x", detail: "https://x.dev", status: .running), "acp step")
    }

    test("codex exec events") {
        let started = #"{"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"/bin/zsh -lc 'echo hi > hi.txt'","aggregated_output":"","exit_code":null,"status":"in_progress"}}"#
        guard case .step(let s)? = CodexExecProvider.events(started).first else { check(false, "no step"); return }
        check(s.kind == .execute && s.detail == "echo hi > hi.txt" && s.status == .running, "command started")
        let failed = #"{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"ls","exit_code":2,"status":"failed"}}"#
        if case .step(let f)? = CodexExecProvider.events(failed).first { check(f.status == .failed, "command failed") } else { check(false, "no fail step") }
        let search = #"{"type":"item.completed","item":{"id":"ws_1","type":"web_search","query":"andrew ng"}}"#
        if case .step(let w)? = CodexExecProvider.events(search).first { check(w.kind == .search && w.detail == "andrew ng" && w.status == .done, "web search") } else { check(false, "no search") }
        let final = #"{"type":"item.completed","item":{"id":"item_4","type":"agent_message","text":"{\"edits\":[]}"}}"#
        check(CodexExecProvider.events(final).isEmpty, "final answer is not a thought")
        check(CodexExecProvider.policyArguments(.full).contains("workspace-write"), "full sandbox")
        check(CodexExecProvider.policyArguments(.research).contains("read-only"), "research sandbox")
    }

    test("codex models cache loading and fallback") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-codex-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cacheURL = dir.appendingPathComponent("models_cache.json")
        let json = #"""
        {
          "models": [
            {"slug": "gpt-6.2-astra", "display_name": "GPT-6.2-Astra", "visibility": "list", "priority": 2},
            {"slug": "gpt-reserve", "display_name": "GPT-Reserve", "visibility": "hide", "priority": 0},
            {"slug": "gpt-6.2-sol", "display_name": "GPT-6.2-Sol", "visibility": "list", "priority": 1},
            {"slug": "gpt-no-name", "display_name": "  ", "visibility": "list", "priority": 5},
            {"slug": "gpt-no-priority", "visibility": "list"},
            {"slug": "gpt-6.2-sol", "display_name": "Duplicate", "visibility": "list", "priority": 9},
            {"slug": "gpt-unlisted", "display_name": "Unlisted", "priority": 0}
          ]
        }
        """#
        try Data(json.utf8).write(to: cacheURL)
        let loaded = CodexExecProvider.availableModels(cacheURL: cacheURL)
        check(loaded == [
            ModelInfo(id: "", name: "Default (from ~/.codex/config.toml)"),
            ModelInfo(id: "gpt-6.2-sol", name: "GPT-6.2-Sol"),
            ModelInfo(id: "gpt-6.2-astra", name: "GPT-6.2-Astra"),
            ModelInfo(id: "gpt-no-name", name: "gpt-no-name"),
            ModelInfo(id: "gpt-no-priority", name: "gpt-no-priority")
        ], "filters visibility==list, sorts by priority, maps slug/display_name, prepends default")

        let expectedFallback = [
            ModelInfo(id: "", name: "Default (from ~/.codex/config.toml)"),
            ModelInfo(id: "gpt-6.1-sol", name: "gpt-6.1-sol"),
            ModelInfo(id: "gpt-6-luna", name: "gpt-6-luna")
        ]
        let missingURL = dir.appendingPathComponent("missing.json")
        check(CodexExecProvider.availableModels(cacheURL: missingURL) == expectedFallback,
              "falls back to hardcoded list when cache file is absent")

        try Data("not valid json".utf8).write(to: cacheURL)
        check(CodexExecProvider.availableModels(cacheURL: cacheURL) == expectedFallback,
              "falls back to hardcoded list when cache file is unreadable/corrupt")

        try Data(#"{"models":[{"slug":"hidden","visibility":"hide","priority":1}]}"#.utf8).write(to: cacheURL)
        check(CodexExecProvider.availableModels(cacheURL: cacheURL) == expectedFallback,
              "falls back to hardcoded list when no models have visibility==list")
    }

    test("claude stream-json events") {
        let names = ClaudeCodeProvider.ToolNames()
        let use = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu1","name":"WebFetch","input":{"url":"https://a.b","prompt":"x"}}]}}"#
        guard case .step(let s)? = ClaudeCodeProvider.events(use, names: names).first else { check(false, "no step"); return }
        check(s.kind == .fetch && s.detail == "https://a.b" && s.status == .running, "tool_use")
        let res = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","is_error":true,"content":"nope"}]}}"#
        if case .step(let r)? = ClaudeCodeProvider.events(res, names: names).first { check(r.status == .failed && r.kind == .fetch, "tool_result") } else { check(false, "no result") }
        let so = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu2","name":"StructuredOutput","input":{}}]}}"#
        check(ClaudeCodeProvider.events(so, names: names).isEmpty, "StructuredOutput hidden")
        check(ClaudeCodeProvider.policyArguments(.research).contains("WebFetch,WebSearch,Read,Grep,Glob"), "research tools")
        check(!ClaudeCodeProvider.policyArguments(.research).joined().contains("Bash"), "research has no Bash")
    }

    test("document id round-trips; old docs get one") {
        var d = MarginsDocument(html: "<h1>x</h1>")
        d.intents = [Intent(step: 1, text: "t")]
        d.intents[0].steps = [AgentStep(id: "a", kind: .fetch, title: "Fetch", status: .done)]
        let back = try MarginsDocument.decode(try d.encoded())
        check(back.id == d.id, "id persisted")
        check(back.intents[0].steps?.first?.kind == .fetch, "steps persisted")
        let legacy = try MarginsDocument.decode(Data(#"{"html":"","intents":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"instruction","step":1,"text":"t","createdAt":"2026-01-01T00:00:00Z","status":"done","summary":"","notes":[],"refinements":[],"provider":""}],"versions":[],"nextStep":2}"#.utf8))
        check(legacy.intents[0].steps == nil, "legacy intent decodes")
    }

}
