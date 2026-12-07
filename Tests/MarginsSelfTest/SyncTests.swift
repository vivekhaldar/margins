import Foundation
@testable import MarginsCore

func runSyncTests() {
    test("SyncIndex round trip and recency sorting") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-idx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let idxURL = dir.appendingPathComponent("sync-index.json")
        let d1 = UUID()
        let d2 = UUID()
        var index = SyncIndex(folderID: "f1", startPageToken: "10", lastSyncedAt: Date(timeIntervalSince1970: 1_700_000_000))
        index.setEntry(SyncEntry(docID: d1, driveFileId: "r1", lastSyncedRevision: "rev1", filename: "Older.margins", title: "Older", modifiedAt: Date(timeIntervalSince1970: 1000), state: .synced))
        index.setEntry(SyncEntry(docID: d2, driveFileId: "r2", lastSyncedRevision: "rev2", filename: "Newer.margins", title: "Newer", modifiedAt: Date(timeIntervalSince1970: 2000), state: .conflict, conflictFilename: "Newer (Conflict).margins"))
        try index.save(to: idxURL)

        let loaded = SyncIndex.load(from: idxURL)
        check(loaded == index, "SyncIndex round trips identically")
        check(loaded.sortedByRecency.map(\.docID) == [d2, d1], "sortedByRecency puts newest first")
        check(loaded.conflictCount == 1, "conflictCount counts conflict entries")
        check(loaded.entry(forDriveFileId: "r1")?.docID == d1, "lookup by driveFileId")
    }

    let syncSem = DispatchSemaphore(value: 0)
    Task {
        // 1. Initial upload, rename in place without duplicate, and incremental pull with Markdown regeneration
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-1-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            let fixedDate = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 UTC
            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "Studio.local",
                now: { fixedDate }
            )

            var doc = MarginsDocument()
            doc.snapshot(html: "<h1>Untitled</h1><p>Draft</p>", slug: "init", author: .you)
            let untitledURL = dir.appendingPathComponent("Untitled.margins")
            try doc.encoded().write(to: untitledURL, options: .atomic)

            let status1 = await engine.syncAll(uploadExistingLocal: true)
            if case .synced = status1 { check(true, "initial sync succeeds") } else { check(false, "expected synced, got \(status1)") }
            let fileCount1 = await backend.fileCount()
            check(fileCount1 == 1, "one file uploaded to Drive")
            let entry1 = await engine.currentIndex().entry(for: doc.id)
            check(entry1?.driveFileId != nil && entry1?.state == .synced, "index tracks driveFileId and synced state")

            // Rename Untitled.margins -> Roadmap.margins (same doc.id)
            doc.snapshot(html: "<h1>Roadmap</h1><p>Updated</p>", slug: "rename", author: .you)
            let renamedURL = dir.appendingPathComponent("Roadmap.margins")
            try FileManager.default.removeItem(at: untitledURL)
            try doc.encoded().write(to: renamedURL, options: .atomic)

            _ = await engine.pushDocument(at: renamedURL)
            let fileCount2 = await backend.fileCount()
            check(fileCount2 == 1, "rename updates in place without creating duplicate on Drive")
            let remoteMeta = await backend.fileMeta(entry1!.driveFileId!)
            check(remoteMeta?.name == "Roadmap.margins", "Drive filename updated in place")

            // Remote edit from Machine B pulled incrementally via changes.list
            var remoteDoc = doc
            remoteDoc.snapshot(html: "<h1>Roadmap</h1><p>From Mac B</p>", slug: "mac b", author: .you)
            _ = try await backend.updateRemote(fileID: entry1!.driveFileId!, doc: remoteDoc)

            _ = await engine.syncAll()
            let pulled = try MarginsDocument.decode(Data(contentsOf: renamedURL))
            check(pulled.html.contains("From Mac B"), "incremental pull updates local .margins file")
            let mdURL = dir.appendingPathComponent("Roadmap.md")
            let md = (try? String(contentsOf: mdURL, encoding: .utf8)) ?? ""
            check(md.contains("From Mac B"), "pull regenerates local Markdown mirror")
        } catch {
            check(false, "sync engine lifecycle test threw \(error)")
        }

        // 2. V1 Conflict resolution (zero data loss) when remote moved ahead before push
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-2-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            let fixedDate = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01
            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "MacBook-Pro.local",
                now: { fixedDate }
            )

            var doc = MarginsDocument()
            doc.snapshot(html: "<h1>Notes</h1><p>Base</p>", slug: "base", author: .you)
            let url = dir.appendingPathComponent("Notes.margins")
            try doc.encoded().write(to: url, options: .atomic)
            _ = await engine.syncAll()
            let driveID = await engine.currentIndex().entry(for: doc.id)!.driveFileId!

            // Machine B updates Drive first
            var macBDoc = doc
            macBDoc.snapshot(html: "<h1>Notes</h1><p>Mac B edit</p>", slug: "b", author: .you)
            _ = try await backend.updateRemote(fileID: driveID, doc: macBDoc)

            // Machine A edits locally offline and pushes
            var macADoc = doc
            macADoc.snapshot(html: "<h1>Notes</h1><p>Mac A edit</p>", slug: "a", author: .you)
            try macADoc.encoded().write(to: url, options: .atomic)

            let conflictStatus = await engine.pushDocument(at: url)
            check(conflictStatus == .conflict(count: 1), "divergent push detects conflict")
            let entry = await engine.currentIndex().entry(for: doc.id)
            check(entry?.state == .conflict, "entry marked conflict")
            check(entry?.conflictFilename == "Notes (Conflict on MacBook-Pro 2025-01-01).margins", "conflict copy named with host and date")
            let conflictURL = dir.appendingPathComponent(entry!.conflictFilename!)
            let conflictDoc = try MarginsDocument.decode(Data(contentsOf: conflictURL))
            let canonicalDoc = try MarginsDocument.decode(Data(contentsOf: url))
            check(conflictDoc.id != doc.id, "conflict copy receives a distinct doc.id")
            check(canonicalDoc.html.contains("Mac A edit"), "local-first conflict keeps local edit in canonical file")
            check(conflictDoc.html.contains("Mac B edit"), "conflict copy preserves remote edit")

            // Clearing the conflict and resyncing settles cleanly without regenerating conflicts.
            await engine.clearConflict(for: doc.id)
            let settledStatus = await engine.syncAll()
            if case .synced = settledStatus { check(true, "clearConflict + syncAll settles to synced") } else { check(false, "expected synced after clearing conflict, got \(settledStatus)") }
            let settledIndex = await engine.currentIndex()
            check(settledIndex.conflictCount == 0, "no conflicts remain after clear + resync")
            check(settledIndex.entry(for: doc.id)?.filename == "Notes.margins", "canonical entry still points to Notes.margins")
            check(settledIndex.entry(for: conflictDoc.id)?.filename == entry?.conflictFilename, "conflict copy is indexed under its own doc.id")
        } catch {
            check(false, "conflict resolution test threw \(error)")
        }

        // 2b. Duplicate doc.id guard and self-healing for legacy conflict copies
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-dup-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            let indexURL = dir.appendingPathComponent("sync-index.json")
            let engine = SyncEngine(backend: backend, documentsFolder: dir, indexURL: indexURL, hostName: "Studio")

            var doc = MarginsDocument()
            doc.snapshot(html: "<h1>Canonical</h1><p>Original</p>", slug: "orig", author: .you)
            let canonicalURL = dir.appendingPathComponent("Canonical.margins")
            let canonicalData = try doc.encoded()
            try canonicalData.write(to: canonicalURL, options: .atomic)
            _ = await engine.syncAll()
            let driveID = await engine.currentIndex().entry(for: doc.id)!.driveFileId!
            let originalRev = await backend.fileMeta(driveID)?.headRevisionId

            // Simulate a legacy conflict copy sharing the exact same doc.id (plus an unknown field)
            let conflictName = "Canonical (Conflict on Mac 2025-01-01).margins"
            let conflictURL = dir.appendingPathComponent(conflictName)
            var conflictJSON = try JSONSerialization.jsonObject(with: canonicalData) as! [String: Any]
            conflictJSON["html"] = "<h1>Canonical</h1><p>Stale conflict edit</p>"
            conflictJSON["extraField"] = "preserve-me"
            let conflictBytes = try JSONSerialization.data(withJSONObject: conflictJSON, options: [.sortedKeys])
            try conflictBytes.write(to: conflictURL, options: .atomic)

            // Also simulate a non-conflict manual copy sharing doc.id
            let manualCopyURL = dir.appendingPathComponent("Zzz Manual Copy.margins")
            try conflictBytes.write(to: manualCopyURL, options: .atomic)

            let scanned = await engine.scanLocalLibrary()
            let canonicalEntry = scanned.entry(for: doc.id)
            check(canonicalEntry?.filename == "Canonical.margins", "scanLibrary keeps canonical filename despite duplicate-ID files")
            check(canonicalEntry?.state == .synced, "duplicate-ID files do not flip canonical entry to pendingUpload")

            let healedData = try Data(contentsOf: conflictURL)
            let healedFields = try JSONSerialization.jsonObject(with: healedData) as? [String: Any]
            let healedDoc = try MarginsDocument.decode(healedData)
            check(healedDoc.id != doc.id, "duplicate conflict copy is reassigned a fresh doc.id on disk")
            check(healedFields?["extraField"] as? String == "preserve-me", "reassigned conflict copy preserves unknown fields")

            let manualCopyDoc = try MarginsDocument.decode(Data(contentsOf: manualCopyURL))
            check(manualCopyDoc.id != doc.id && manualCopyDoc.id != healedDoc.id, "non-conflict manual duplicate is also reassigned a distinct doc.id")
            check(scanned.entry(for: manualCopyDoc.id)?.filename == "Zzz Manual Copy.margins", "manual duplicate is indexed under its own doc.id")

            // Simulate an open window overwriting the conflict copy back with the old ID:
            // re-healing must converge deterministically to the same ID without creating ghost entries.
            let afterSync = await engine.syncAll()
            if case .synced = afterSync { check(true, "syncAll after duplicate-ID self-heal settles to synced") } else { check(false, "expected synced, got \(afterSync)") }
            let afterRev = await backend.fileMeta(driveID)?.headRevisionId
            check(afterRev == originalRev, "canonical Drive file is not overwritten by duplicate conflict copy")

            try conflictBytes.write(to: conflictURL, options: .atomic)
            let rescan = await engine.scanLocalLibrary()
            let rehealedDoc = try MarginsDocument.decode(Data(contentsOf: conflictURL))
            check(rehealedDoc.id == healedDoc.id, "repeated self-heal converges deterministically to the same doc.id")
            check(rescan.entries.count == 3, "repeated self-heal leaves no ghost entries")

            // Hijacked index recovery: even if existing.filename pointed at a conflict copy, prefer non-conflict file.
            let hijackedDir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-hijack-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: hijackedDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: hijackedDir) }
            let hijackedIdxURL = hijackedDir.appendingPathComponent("sync-index.json")
            try canonicalData.write(to: hijackedDir.appendingPathComponent("Paseo.margins"), options: .atomic)
            try conflictBytes.write(to: hijackedDir.appendingPathComponent("Paseo (Conflict on Air 2025-01-01).margins"), options: .atomic)
            var hijackedIdx = SyncIndex(folderID: "f1", startPageToken: "1")
            hijackedIdx.setEntry(SyncEntry(
                docID: doc.id,
                driveFileId: "r1",
                lastSyncedRevision: "1",
                lastSyncedContentHash: SyncEngine.sha256Hex(canonicalData),
                filename: "Paseo (Conflict on Air 2025-01-01).margins",
                title: "Paseo",
                state: .conflict,
                conflictFilename: "Paseo (Conflict on Pro 2025-01-02).margins"
            ))
            try hijackedIdx.save(to: hijackedIdxURL)
            let recoveringEngine = SyncEngine(backend: InMemorySyncBackend(), documentsFolder: hijackedDir, indexURL: hijackedIdxURL)
            let recovered = await recoveringEngine.scanLocalLibrary()
            check(recovered.entry(for: doc.id)?.filename == "Paseo.margins", "scanLibrary recovers canonical non-conflict file from hijacked index")
        } catch {
            check(false, "duplicate doc.id regression test threw \(error)")
        }

        // 3. Offline queue + retry, deduplication by doc.id, and cloudOnly on-demand download
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-3-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            var cloudDoc = MarginsDocument()
            cloudDoc.snapshot(html: "<h1>Remote Only</h1><p>In Drive</p>", slug: "remote", author: .you)
            _ = try await backend.seedRemote(doc: cloudDoc, name: "Remote Only.margins")

            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "Mini"
            )

            // Lazy initial sync indexes remote doc as cloudOnly without downloading
            _ = await engine.syncAll(uploadExistingLocal: false, lazyDownload: true)
            let cloudEntry = await engine.currentIndex().entry(for: cloudDoc.id)
            check(cloudEntry?.state == .cloudOnly, "lazy sync marks remote doc as cloudOnly")
            check(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("Remote Only.margins").path), "cloudOnly file not yet on disk")

            // On-demand download via ensureLocal
            let downloadedURL = try await engine.ensureLocal(docID: cloudDoc.id)
            check(FileManager.default.fileExists(atPath: downloadedURL.path), "ensureLocal downloads file on demand")
            let afterEntry = await engine.currentIndex().entry(for: cloudDoc.id)
            check(afterEntry?.state == .synced, "entry transitions to synced after on-demand download")

            // Offline write queues as pendingUpload, then flushes when back online
            await backend.setOffline(true)
            var localDoc = MarginsDocument()
            localDoc.snapshot(html: "<h1>Offline Draft</h1><p>Plane mode</p>", slug: "offline", author: .you)
            let offlineURL = dir.appendingPathComponent("Offline Draft.margins")
            try localDoc.encoded().write(to: offlineURL, options: .atomic)
            let offlineStatus = await engine.pushDocument(at: offlineURL)
            check(offlineStatus == .offline(pendingCount: 1), "offline push reports offline with 1 pending")

            await backend.setOffline(false)
            let onlineStatus = await engine.syncAll()
            if case .synced = onlineStatus { check(true, "queued offline document uploads once back online") } else { check(false, "expected synced after reconnect, got \(onlineStatus)") }
            let syncedOfflineEntry = await engine.currentIndex().entry(for: localDoc.id)
            check(syncedOfflineEntry?.state == .synced && syncedOfflineEntry?.driveFileId != nil, "offline doc now has driveFileId")
        } catch {
            check(false, "offline queue & cloudOnly test threw \(error)")
        }

        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let indexURL = dir.appendingPathComponent("sync-index.json")
            let backend = InMemorySyncBackend()
            let legacy = Data(#"{"html":"<h1>Legacy</h1>","intents":[],"versions":[],"nextStep":1,"extra":"keep"}"#.utf8)
            let localURL = dir.appendingPathComponent("Draft.margins")
            try legacy.write(to: localURL)

            // Simulate an older upload with the ID only in Drive metadata and the index.
            let id = UUID()
            let remote = try await backend.upload(data: legacy, name: localURL.lastPathComponent, docID: id,
                                                  folderID: "drive-folder-1", existingFileID: nil)
            var index = SyncIndex(folderID: "drive-folder-1", startPageToken: "0")
            index.setEntry(SyncEntry(docID: id, driveFileId: remote.id, lastSyncedRevision: remote.headRevisionId,
                                     lastSyncedContentHash: SyncEngine.sha256Hex(legacy), filename: remote.name,
                                     title: "Legacy", state: .cloudOnly))
            index.setEntry(SyncEntry(docID: UUID(), filename: remote.name, title: "Legacy"))
            try index.save(to: indexURL)
            let recovering = SyncEngine(backend: backend, documentsFolder: dir, indexURL: indexURL)
            _ = await recovering.syncAll()
            let migrated = try Data(contentsOf: localURL)
            let fields = try JSONSerialization.jsonObject(with: migrated) as? [String: Any]
            check(fields?["id"] as? String == id.uuidString && fields?["extra"] as? String == "keep",
                  "legacy scan persists the existing Drive identity and preserves unknown fields")
            let uploaded = try await backend.download(fileID: remote.id)
            check(uploaded == migrated, "legacy upload sends the same identified bytes stored on disk")
            let recovered = await recovering.currentIndex()
            check(recovered.entries.count == 1 && recovered.pendingUploadCount == 0, "stale local ID is removed after migration")

            // A distinct legacy file with identical bytes must retain its own identity.
            let otherURL = dir.appendingPathComponent("Copy.margins")
            try legacy.write(to: otherURL)
            _ = await recovering.pushDocument(at: otherURL)
            let other = try MarginsDocument.decode(Data(contentsOf: otherURL))
            check(other.id != id, "autosave migrates a separate legacy file independently")
            let restarted = SyncEngine(backend: backend, documentsFolder: dir, indexURL: indexURL)
            _ = await restarted.syncAll()
            _ = await restarted.syncAll()
            let count = await backend.fileCount()
            let settled = await restarted.currentIndex()
            let localNames = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".margins") }
            check(count == 2 && settled.entries.count == 2 && settled.pendingUploadCount == 0 && localNames.count == 2,
                  "repeated sync and restart create no local or Drive duplicates")
        } catch {
            check(false, "legacy local migration threw \(error)")
        }

        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appendingPathComponent("Shared.margins")
            try Data(#"{"html":"","intents":[],"versions":[],"nextStep":1}"#.utf8).write(to: url)
            let ids = try await withThrowingTaskGroup(of: UUID.self) { group in
                for _ in 0..<8 {
                    group.addTask { try SyncDocument.load(at: url, index: SyncIndex()).document.id }
                }
                var ids = Set<UUID>()
                for try await id in group { ids.insert(id) }
                return ids
            }
            let stored = try MarginsDocument.decode(Data(contentsOf: url))
            check(ids == [stored.id], "overlapping editor and sync reads adopt one persisted legacy identity")
        } catch {
            check(false, "concurrent legacy migration threw \(error)")
        }

        for lazy in [false, true] {
            do {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: dir) }
                let backend = InMemorySyncBackend()
                let remoteID = UUID()
                let legacy = Data(#"{"html":"<h1>From Drive</h1>","versions":[],"intents":[],"nextStep":1}"#.utf8)
                let remote = try await backend.upload(data: legacy, name: "Old.margins", docID: remoteID,
                                                      folderID: "drive-folder-1", existingFileID: nil)
                let engine = SyncEngine(backend: backend, documentsFolder: dir, indexURL: dir.appendingPathComponent("index.json"))
                _ = await engine.syncAll(lazyDownload: lazy)
                let url = try await engine.ensureLocal(docID: remoteID)
                let data = try Data(contentsOf: url)
                let doc = try MarginsDocument.decode(data)
                check(doc.id == remoteID, "legacy Drive download persists its metadata ID (lazy=\(lazy))")
                _ = await engine.syncAll()
                let index = await engine.currentIndex()
                let count = await backend.fileCount()
                check(count == 1 && index.entries.count == 1 && index.pendingUploadCount == 0 &&
                      index.entry(for: remoteID)?.lastSyncedContentHash == SyncEngine.sha256Hex(data),
                      "downloaded legacy bytes stay settled on the next scan (lazy=\(lazy))")
                let metadata = await backend.fileMeta(remote.id)
                check(metadata?.headRevisionId == remote.headRevisionId, "a legacy download alone does not trigger a re-upload")
            } catch {
                check(false, "legacy Drive migration threw \(error)")
            }
        }

        syncSem.signal()
    }
    syncSem.wait()

}
