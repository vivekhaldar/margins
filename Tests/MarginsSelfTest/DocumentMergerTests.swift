import Foundation
@testable import MarginsCore

private final class MergeEventFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _autoMerged = false
    var autoMerged: Bool { lock.withLock { _autoMerged } }
    func markAutoMerged() { lock.withLock { _autoMerged = true } }
}

func runDocumentMergerTests() {
    test("DocumentMerger: disjoint paragraph edits auto-merge cleanly") {
        let base = MarginsDocument(html: "<h1>Title</h1><p>First paragraph.</p><p>Second paragraph.</p>")
        var local = base
        local.html = "<h1>Title</h1><p>First paragraph edited locally.</p><p>Second paragraph.</p>"
        var remote = base
        remote.html = "<h1>Title</h1><p>First paragraph.</p><p>Second paragraph edited remotely.</p>"

        let result = DocumentMerger.merge(base: base, local: local, remote: remote)
        check(result.isClean, "disjoint paragraphs produce 0 conflicts")
        check(result.usedAncestor == .baseCache, "used cached base")
        check(result.mergedDocument.html == "<h1>Title</h1><p>First paragraph edited locally.</p><p>Second paragraph edited remotely.</p>",
              "merged HTML contains both paragraph edits")
    }

    test("DocumentMerger: non-overlapping edits in same paragraph auto-merge") {
        let base = MarginsDocument(html: "<p>Teh quick brown fox jumps over the lazy dog.</p>")
        var local = base
        local.html = "<p>The quick brown fox jumps over the lazy dog.</p>"
        var remote = base
        remote.html = "<p>Teh quick brown fox jumps over the lazy dog today.</p>"

        let result = DocumentMerger.merge(base: base, local: local, remote: remote)
        check(result.isClean, "non-overlapping word edits auto-merge cleanly")
        check(result.mergedDocument.html == "<p>The quick brown fox jumps over the lazy dog today.</p>",
              "both typo fix and appended word preserved: got \(result.mergedDocument.html)")
    }

    test("DocumentMerger: overlapping word edits emit single ConflictHunk with wordDiffMetadata") {
        let base = MarginsDocument(html: "<h1>Doc</h1><p>The launch date is Tuesday.</p><p>Footer.</p>")
        var local = base
        local.html = "<h1>Doc</h1><p>The launch date is Wednesday.</p><p>Footer.</p>"
        var remote = base
        remote.html = "<h1>Doc</h1><p>The launch date is Thursday.</p><p>Footer.</p>"

        let result = DocumentMerger.merge(base: base, local: local, remote: remote)
        check(result.conflicts.count == 1, "overlapping word edit emits exactly 1 conflict")
        let hunk = result.conflicts[0]
        check(hunk.blockIndex == 1, "conflict points to block index 1")
        check(hunk.baseHTML == "<p>The launch date is Tuesday.</p>", "baseHTML preserved")
        check(hunk.localHTML == "<p>The launch date is Wednesday.</p>", "localHTML preserved")
        check(hunk.remoteHTML == "<p>The launch date is Thursday.</p>", "remoteHTML preserved")
        check(hunk.wordDiffMetadata.contains { $0.kind == .removed && $0.text.contains("Wednesday") }, "wordDiff marks local removed")
        check(hunk.wordDiffMetadata.contains { $0.kind == .added && $0.text.contains("Thursday") }, "wordDiff marks remote added")
        check(result.mergedDocument.html == local.html, "mergedDocument keeps clean local block without conflict markers")
    }

    test("DocumentMerger: delete vs edit emits ConflictHunk") {
        let base = MarginsDocument(html: "<h1>Doc</h1><p>Keep me.</p><p>Delete or edit.</p>")
        var local = base
        local.html = "<h1>Doc</h1><p>Keep me.</p>"
        var remote = base
        remote.html = "<h1>Doc</h1><p>Keep me.</p><p>Delete or edit — updated remotely.</p>"

        let result = DocumentMerger.merge(base: base, local: local, remote: remote)
        check(result.conflicts.count == 1, "local delete vs remote edit emits conflict")
        check(result.conflicts[0].localHTML == nil, "localHTML is nil when deleted locally")
        check(result.conflicts[0].remoteHTML == "<p>Delete or edit — updated remotely.</p>", "remoteHTML preserved")
    }

    test("DocumentMerger: complex block divergence (table, pre, figure) emits ConflictHunk") {
        let base = MarginsDocument(html: "<table><tr><td>A</td></tr></table><pre><code>let x = 1</code></pre><figure><img src=\"margins-asset://img/a.png\" alt=\"a\"></figure>")
        var local = base
        local.html = "<table><tr><td>Local</td></tr></table><pre><code>let x = 2</code></pre><figure><img src=\"margins-asset://img/local.png\" alt=\"l\"></figure>"
        var remote = base
        remote.html = "<table><tr><td>Remote</td></tr></table><pre><code>let x = 3</code></pre><figure><img src=\"margins-asset://img/remote.png\" alt=\"r\"></figure>"

        let result = DocumentMerger.merge(base: base, local: local, remote: remote)
        check(result.conflicts.count == 3, "divergent table, pre, and figure each emit a conflict hunk")
    }

    test("DocumentMerger: identical edits on both sides auto-merge with zero conflicts") {
        let base = MarginsDocument(html: "<p>Original</p>")
        var local = base
        local.html = "<p>Same update</p>"
        var remote = base
        remote.html = "<p>Same update</p>"

        let result = DocumentMerger.merge(base: base, local: local, remote: remote)
        check(result.isClean, "identical edits on both sides produce 0 conflicts")
        check(result.mergedDocument.html == "<p>Same update</p>", "merged HTML matches shared edit")
    }

    test("DocumentMerger: metadata unions (assets, versions, intents, annotationRuns, annotations)") {
        let sharedIntentID = UUID()
        let sharedRunID = UUID()
        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

        var base = MarginsDocument(html: "<p>Base</p>")
        base.snapshot(html: "<p>Base</p>", slug: "v1", author: .you, at: baseTime)

        var local = base
        local.assets["hashA"] = Asset(mime: "image/png", data: Data([1, 2]))
        local.snapshot(html: "<p>Local</p>", slug: "local v2", author: .you, at: baseTime.addingTimeInterval(10))
        local.intents = [
            Intent(id: sharedIntentID, step: 1, text: "Prompt", createdAt: baseTime, status: .pending,
                   refinements: [Intent.Refinement(text: "Ref A", at: baseTime.addingTimeInterval(5))]),
            Intent(step: 2, text: "Local prompt", createdAt: baseTime.addingTimeInterval(20), status: .done),
        ]
        local.annotationRuns = [
            AnnotationRun(id: sharedRunID, intentId: sharedIntentID, step: 1, provider: "Claude", model: "opus",
                          createdAt: baseTime, instruction: "Prompt", status: "pending"),
        ]
        local.annotations = DocumentAnnotations(fields: [
            "revision": .number(3),
            "comments": .array([.object(["id": .string("c1"), "text": .string("Local comment")])]),
        ])
        local.nextStep = 3

        var remote = base
        remote.assets["hashB"] = Asset(mime: "image/png", data: Data([3, 4]))
        remote.snapshot(html: "<p>Remote</p>", slug: "remote v2", author: .you, at: baseTime.addingTimeInterval(15))
        remote.intents = [
            Intent(id: sharedIntentID, step: 1, text: "Prompt", createdAt: baseTime, status: .done,
                   summary: "Finished",
                   refinements: [Intent.Refinement(text: "Ref B", at: baseTime.addingTimeInterval(8))]),
            Intent(step: 3, text: "Remote prompt", createdAt: baseTime.addingTimeInterval(25), status: .reviewed),
        ]
        remote.annotationRuns = [
            AnnotationRun(id: sharedRunID, intentId: sharedIntentID, step: 1, provider: "Claude", model: "opus",
                          createdAt: baseTime, instruction: "Prompt", summary: "Run summary", status: "done"),
        ]
        remote.annotations = DocumentAnnotations(fields: [
            "revision": .number(5),
            "comments": .array([.object(["id": .string("c2"), "text": .string("Remote comment")])]),
        ])
        remote.nextStep = 4

        let result = DocumentMerger.merge(base: base, local: local, remote: remote)
        let m = result.mergedDocument
        check(m.assets.keys.contains("hashA") && m.assets.keys.contains("hashB"), "assets unioned by hash")
        check(m.versions.count == 3, "versions unioned by ID")
        check(m.versions.map(\.number) == [1, 2, 3], "versions renumbered sequentially")
        check(m.intents.count == 3, "intents unioned by UUID")
        let sharedIntent = m.intents.first { $0.id == sharedIntentID }
        check(sharedIntent?.status == .done, "shared intent takes more advanced status")
        check(sharedIntent?.refinements.count == 2, "shared intent unions refinements")
        check(m.annotationRuns.first { $0.id == sharedRunID }?.status == "done", "shared annotationRun takes more advanced status")
        check(m.nextStep == 4, "nextStep = max(local, remote)")
        if case .array(let comments) = m.annotations.fields["comments"] {
            check(comments.count == 2, "annotations comments unioned by ID")
        } else {
            check(false, "annotations comments missing")
        }
    }

    test("DocumentMerger: Version.id ancestor fallback and 2-way fallback") {
        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
        var common = MarginsDocument(html: "<p>A</p><p>B</p>")
        common.snapshot(html: "<p>A</p><p>B</p>", slug: "init", author: .you, at: baseTime)

        var local = common
        local.snapshot(html: "<p>A local</p><p>B</p>", slug: "local", author: .you, at: baseTime.addingTimeInterval(10))
        var remote = common
        remote.snapshot(html: "<p>A</p><p>B remote</p>", slug: "remote", author: .you, at: baseTime.addingTimeInterval(20))

        // No cached base -> falls back to shared Version.id and auto-merges cleanly.
        let fallbackResult = DocumentMerger.merge(base: nil, local: local, remote: remote)
        check(fallbackResult.usedAncestor == .sharedVersion, "uses sharedVersion fallback")
        check(fallbackResult.isClean, "sharedVersion fallback auto-merges disjoint paragraphs")
        check(fallbackResult.mergedDocument.html == "<p>A local</p><p>B remote</p>", "merged HTML from sharedVersion")

        // No shared version at all -> 2-way fallback keeps identical blocks and marks differing ones.
        let indepLocal = MarginsDocument(html: "<h1>Same</h1><p>Local only</p><p>Shared footer</p>")
        let indepRemote = MarginsDocument(html: "<h1>Same</h1><p>Remote only</p><p>Shared footer</p>")
        let twoWay = DocumentMerger.merge(base: nil, local: indepLocal, remote: indepRemote)
        check(twoWay.usedAncestor == .twoWayFallback, "uses twoWayFallback when no shared ancestor")
        check(twoWay.conflicts.count == 1, "2-way fallback marks only differing region as conflict")
        check(twoWay.conflicts[0].blockIndex == 1, "2-way conflict points to differing block")
    }

    let sem = DispatchSemaphore(value: 0)
    Task {
        // End-to-end SyncEngine: clean divergence auto-merges, records version, updates sync-bases, pushes
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-merge-clean-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            let fixedDate = Date(timeIntervalSince1970: 1_735_689_600)
            let eventFlag = MergeEventFlag()
            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "MacA.local",
                now: { fixedDate },
                onEvent: { event in
                    if case .documentAutoMerged = event { eventFlag.markAutoMerged() }
                }
            )

            var doc = MarginsDocument()
            let initialHTML = "<h1>Spec</h1><p>Paragraph one.</p><p>Paragraph two.</p>"
            doc.snapshot(html: initialHTML, slug: "init", author: .you, at: fixedDate)
            let url = dir.appendingPathComponent("Spec.margins")
            try doc.encoded().write(to: url, options: .atomic)
            _ = await engine.syncAll()
            let driveID = await engine.currentIndex().entry(for: doc.id)!.driveFileId!
            check(engine.baseStore.loadBase(for: doc.id)?.html == initialHTML, "base cache written after initial push")

            // Mac B edits paragraph two remotely.
            var macB = doc
            macB.snapshot(html: "<h1>Spec</h1><p>Paragraph one.</p><p>Paragraph two from Mac B.</p>", slug: "mac b", author: .you, at: fixedDate.addingTimeInterval(10))
            _ = try await backend.updateRemote(fileID: driveID, doc: macB)

            // Mac A edits paragraph one locally and pushes.
            var macA = doc
            macA.snapshot(html: "<h1>Spec</h1><p>Paragraph one from Mac A.</p><p>Paragraph two.</p>", slug: "mac a", author: .you, at: fixedDate.addingTimeInterval(20))
            try macA.encoded().write(to: url, options: .atomic)

            let status = await engine.pushDocument(at: url)
            if case .synced = status { check(true, "clean divergence auto-merges and settles in synced") }
            else { check(false, "expected synced after clean auto-merge, got \(status)") }
            check(eventFlag.autoMerged, "documentAutoMerged event emitted")

            let mergedLocal = try MarginsDocument.decode(Data(contentsOf: url))
            check(mergedLocal.html == "<h1>Spec</h1><p>Paragraph one from Mac A.</p><p>Paragraph two from Mac B.</p>",
                  "local file contains auto-merged paragraphs")
            check(mergedLocal.versions.last?.slug == "auto-merged sync", "auto-merged sync version snapshot recorded")

            let remoteBytes = try await backend.download(fileID: driveID)
            let remoteAfter = try MarginsDocument.decode(remoteBytes)
            check(remoteAfter.html == mergedLocal.html, "auto-merged document pushed to Drive")
            check(engine.baseStore.loadBase(for: doc.id)?.html == mergedLocal.html, "base cache updated after auto-merge push")
        } catch {
            check(false, "clean auto-merge e2e threw \(error)")
        }

        // End-to-end SyncEngine: conflicting divergence persists sidecar, blocks upload, resolves & pushes
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-merge-conflict-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            let fixedDate = Date(timeIntervalSince1970: 1_735_689_600)
            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "MacA.local",
                now: { fixedDate }
            )

            var doc = MarginsDocument()
            doc.snapshot(html: "<h1>Plan</h1><p>Intro stays clean.</p><p>Target is Q1.</p>", slug: "init", author: .you, at: fixedDate)
            let url = dir.appendingPathComponent("Plan.margins")
            try doc.encoded().write(to: url, options: .atomic)
            _ = await engine.syncAll()
            let driveID = await engine.currentIndex().entry(for: doc.id)!.driveFileId!

            // Mac B edits both paragraphs.
            var macB = doc
            macB.snapshot(html: "<h1>Plan</h1><p>Intro updated remotely.</p><p>Target is Q3.</p>", slug: "mac b", author: .you, at: fixedDate.addingTimeInterval(10))
            _ = try await backend.updateRemote(fileID: driveID, doc: macB)

            // Mac A edits only the second paragraph overlappingly.
            var macA = doc
            macA.snapshot(html: "<h1>Plan</h1><p>Intro stays clean.</p><p>Target is Q2.</p>", slug: "mac a", author: .you, at: fixedDate.addingTimeInterval(20))
            try macA.encoded().write(to: url, options: .atomic)

            let conflictStatus = await engine.pushDocument(at: url)
            check(conflictStatus == .conflict(count: 1), "overlapping edit enters conflict state")

            // Clean hunk (paragraph 1) was applied immediately, conflicting hunk keeps local (Q2) without markers.
            let onDisk = try MarginsDocument.decode(Data(contentsOf: url))
            check(onDisk.html == "<h1>Plan</h1><p>Intro updated remotely.</p><p>Target is Q2.</p>",
                  "clean hunks applied immediately while conflicting block keeps local text")

            let sidecar = await engine.conflictSidecar(for: doc.id)
            check(sidecar?.hunks.count == 1, "sidecar persists 1 unresolved ConflictHunk")
            check(sidecar?.hunks.first?.blockIndex == 2, "sidecar hunk points to block index 2")

            // Resolve manually and complete.
            var resolved = onDisk
            resolved.html = "<h1>Plan</h1><p>Intro updated remotely.</p><p>Target is Q2/Q3.</p>"
            let resolvedStatus = try await engine.completeConflictResolution(for: doc.id, resolvedDocument: resolved)
            if case .synced = resolvedStatus { check(true, "completing conflict resolution pushes and settles in synced") }
            else { check(false, "expected synced after conflict resolution, got \(resolvedStatus)") }
            let sidecarAfter = await engine.conflictSidecar(for: doc.id)
            check(sidecarAfter == nil, "conflict sidecar removed after resolution")

            let finalLocal = try MarginsDocument.decode(Data(contentsOf: url))
            check(finalLocal.versions.last?.slug == "resolved sync conflict", "resolved sync conflict version snapshot recorded")
            let remoteAfter = try MarginsDocument.decode(await backend.download(fileID: driveID))
            check(remoteAfter.html == resolved.html, "resolved document pushed to Drive")
        } catch {
            check(false, "conflicting merge e2e threw \(error)")
        }

        // Phase 3: ExternalReloadGuard lastLoadedDocument + DocumentMerger reuse + clean Markdown export
        do {
            var guardState = ExternalReloadGuard()
            var loaded = MarginsDocument()
            loaded.html = "<h1>Notes</h1><p>First.</p><p>Second.</p>"
            guardState.lastLoadedDocument = loaded
            var localUnsaved = loaded
            localUnsaved.html = "<h1>Notes</h1><p>First edited locally.</p><p>Second.</p>"
            var diskUpdate = loaded
            diskUpdate.html = "<h1>Notes</h1><p>First.</p><p>Second edited on disk.</p>"

            let extMerge = DocumentMerger.merge(base: guardState.lastLoadedDocument, local: localUnsaved, remote: diskUpdate)
            check(extMerge.conflicts.isEmpty, "external change auto-merges cleanly using lastLoadedDocument as base")
            check(extMerge.mergedDocument.html == "<h1>Notes</h1><p>First edited locally.</p><p>Second edited on disk.</p>",
                  "external merge combines local and disk edits")

            // Orphaned annotation on a deleted block stays intact without dropping unrelated comments
            var aLocal = loaded
            aLocal.html = "<h1>Notes</h1><p>Second.</p>"
            aLocal.annotations = DocumentAnnotations(fields: [
                "comments": .array([.object(["id": .string("c-keep"), "quote": .string("Second.")])])
            ])
            var aRemote = loaded
            aRemote.html = "<h1>Notes</h1><p>First.</p><p>Second.</p>"
            aRemote.annotations = DocumentAnnotations(fields: [
                "comments": .array([.object(["id": .string("c-orphan"), "quote": .string("First.")])])
            ])
            let aRes = DocumentMerger.merge(base: loaded, local: aLocal, remote: aRemote)
            if case .array(let comments) = aRes.mergedDocument.annotations.fields["comments"] {
                check(comments.count == 2, "orphaned and surviving comments both preserved during merge")
            } else {
                check(false, "expected comments array after merge")
            }

            // Markdown export never emits conflict-marker markup
            let md = MarkdownExporter.markdown(fromHTML: extMerge.mergedDocument.html)
            check(!md.contains("conflict-card") && !md.contains("<<<<<<<"), "exported Markdown has no conflict markup")

            // Multi-block conflict records localBlockCount accurately
            var splitBase = MarginsDocument()
            splitBase.html = "<p>Original paragraph.</p>"
            var splitLocal = splitBase
            splitLocal.html = "<p>First half.</p><p>Second half.</p>"
            var splitRemote = splitBase
            splitRemote.html = "<p>Rewritten paragraph.</p>"
            let splitRes = DocumentMerger.merge(base: splitBase, local: splitLocal, remote: splitRemote)
            check(splitRes.conflicts.count == 1, "paragraph split vs rewrite emits 1 conflict hunk")
            check(splitRes.conflicts.first?.localBlockCount == 2, "multi-block local conflict records localBlockCount == 2")
        }

        sem.signal()
    }
    sem.wait()
}
