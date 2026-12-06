import Foundation
import MarginsCore

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ initial: Bool) { value = initial }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ next: Bool) { lock.lock(); defer { lock.unlock() }; value = next }
}

private final class LockedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SyncEvent] = []
    func append(_ event: SyncEvent) { lock.lock(); defer { lock.unlock() }; events.append(event) }
    func all() -> [SyncEvent] { lock.lock(); defer { lock.unlock() }; return events }
}

private final class LockedEngineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: SyncEngine?
    func set(_ value: SyncEngine) { lock.lock(); defer { lock.unlock() }; engine = value }
    func get() -> SyncEngine? { lock.lock(); defer { lock.unlock() }; return engine }
}

/// SyncBackend wrapper that invokes an async hook during the first upload to simulate
/// local edits saved to disk while an upload is in flight.
private actor MidUploadHookBackend: SyncBackend {
    private let inner: InMemorySyncBackend
    private var hook: (@Sendable () async -> Void)?
    private var uploadCount = 0

    init(inner: InMemorySyncBackend, onFirstUpload: @escaping @Sendable () async -> Void) {
        self.inner = inner
        self.hook = onFirstUpload
    }

    func totalUploads() -> Int { uploadCount }
    func ensureRootFolder() async throws -> String { try await inner.ensureRootFolder() }
    func listFiles(folderID: String) async throws -> [RemoteFile] { try await inner.listFiles(folderID: folderID) }
    func getStartPageToken() async throws -> String { try await inner.getStartPageToken() }
    func listChanges(pageToken: String, folderID: String) async throws -> ChangesPage { try await inner.listChanges(pageToken: pageToken, folderID: folderID) }
    func getMetadata(fileID: String) async throws -> RemoteFile? { try await inner.getMetadata(fileID: fileID) }
    func download(fileID: String) async throws -> Data { try await inner.download(fileID: fileID) }
    func rename(fileID: String, newName: String) async throws -> RemoteFile { try await inner.rename(fileID: fileID, newName: newName) }
    func delete(fileID: String) async throws { try await inner.delete(fileID: fileID) }

    func upload(data: Data, name: String, docID: UUID, folderID: String, existingFileID: String?) async throws -> RemoteFile {
        uploadCount += 1
        let result = try await inner.upload(data: data, name: name, docID: docID, folderID: folderID, existingFileID: existingFileID)
        if let firstHook = hook {
            hook = nil
            await firstHook()
        }
        return result
    }
}

func runSyncTypingRegressionTests() {
    test("ExternalReloadGuard defers reloads while typing or saving") {
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        let url = URL(fileURLWithPath: "/tmp/Active.margins")
        var guardState = ExternalReloadGuard(recentInputWindow: 2.0)

        check(!guardState.hasUnsavedLocalEdits(now: base), "clean guard reports no unsaved edits")
        check(guardState.shouldReloadImmediately(for: url, busy: false, previewing: false, now: base), "clean guard allows immediate reload")

        // Active unflushed typing blocks reload and captures pending URL + document snapshot.
        var externalDoc = MarginsDocument()
        externalDoc.snapshot(html: "<h1>External</h1><p>From disk</p>", slug: "ext", author: .you)
        guardState.noteEditorDirty(true, now: base)
        check(guardState.hasUnsavedLocalEdits(now: base), "unflushed editor edits mark guard dirty")
        check(!guardState.shouldReloadImmediately(for: url, document: externalDoc, busy: false, previewing: false, now: base), "unflushed edits defer external reload")
        check(guardState.pendingExternalURL == url.standardizedFileURL, "deferred reload records pendingExternalURL")
        check(guardState.pendingExternalDocument == externalDoc, "deferred reload captures pendingExternalDocument")

        // Even after a long typing burst, flushing refreshes lastEditorInputAt for the recent-input window.
        guardState.noteEditorDirty(false, now: base.addingTimeInterval(10.0))
        guardState.hasPendingSave = true
        check(guardState.hasUnsavedLocalEdits(now: base.addingTimeInterval(10.5)), "pending save keeps guard dirty")
        guardState.hasPendingSave = false
        check(guardState.hasUnsavedLocalEdits(now: base.addingTimeInterval(11.0)), "flush refreshes recent-input window after long burst")
        check(!guardState.shouldReloadImmediately(for: url, document: externalDoc, busy: false, previewing: false, now: base.addingTimeInterval(11.0)), "recent input defers reload")

        // Once save completes and recent-input window passes, reload is allowed again.
        check(!guardState.hasUnsavedLocalEdits(now: base.addingTimeInterval(13.0)), "guard clears after save and idle window")
        check(guardState.shouldReloadImmediately(for: url, document: externalDoc, busy: false, previewing: false, now: base.addingTimeInterval(13.0)), "idle guard allows reload")
        check(guardState.pendingExternalURL == nil && guardState.pendingExternalDocument == nil, "immediate reload clears pending external state")
    }

    let sem = DispatchSemaphore(value: 0)
    Task {
        // 1. Remote pull arriving while open window has unsaved local edits is deferred without losing the change
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-defer-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            let canOverwrite = LockedFlag(false)
            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "MacBook.local"
            )
            await engine.setCanOverwriteLocalFile { _, _ in canOverwrite.get() }

            var doc = MarginsDocument()
            doc.snapshot(html: "<h1>Draft</h1><p>Initial</p>", slug: "init", author: .you)
            let url = dir.appendingPathComponent("Draft.margins")
            try doc.encoded().write(to: url, options: .atomic)
            _ = await engine.syncAll()
            let driveID = await engine.currentIndex().entry(for: doc.id)!.driveFileId!
            let tokenBefore = await engine.currentIndex().startPageToken

            // Remote machine updates the file while local window is actively typing.
            var remoteDoc = doc
            remoteDoc.snapshot(html: "<h1>Draft</h1><p>Remote update</p>", slug: "remote", author: .you)
            _ = try await backend.updateRemote(fileID: driveID, doc: remoteDoc)

            _ = await engine.syncAll()
            let diskWhileTyping = try MarginsDocument.decode(Data(contentsOf: url))
            check(diskWhileTyping.html.contains("Initial"), "deferred pull does not overwrite file while user is typing")
            let tokenWhileTyping = await engine.currentIndex().startPageToken
            check(tokenWhileTyping == tokenBefore, "startPageToken does not advance past deferred remote change")

            // Once typing pauses without local edits, the next sync applies the remote update cleanly.
            canOverwrite.set(true)
            _ = await engine.syncAll()
            let diskAfterPause = try MarginsDocument.decode(Data(contentsOf: url))
            check(diskAfterPause.html.contains("Remote update"), "remote update applies once editing pauses")
        } catch {
            check(false, "deferred pull regression test threw \(error)")
        }

        // 2. Local-first conflict on pull keeps local file intact and does not emit documentPulled
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-pull-conflict-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            let events = LockedEvents()
            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "Studio.local",
                onEvent: { events.append($0) }
            )

            var doc = MarginsDocument()
            doc.snapshot(html: "<h1>Essay</h1><p>Base</p>", slug: "base", author: .you)
            let url = dir.appendingPathComponent("Essay.margins")
            try doc.encoded().write(to: url, options: .atomic)
            _ = await engine.syncAll()
            let driveID = await engine.currentIndex().entry(for: doc.id)!.driveFileId!

            // Divergent remote and local edits before syncAll pulls.
            var remoteDoc = doc
            remoteDoc.snapshot(html: "<h1>Essay</h1><p>Remote revision</p>", slug: "remote", author: .you)
            _ = try await backend.updateRemote(fileID: driveID, doc: remoteDoc)

            var localDoc = doc
            localDoc.snapshot(html: "<h1>Essay</h1><p>Local typing</p>", slug: "local", author: .you)
            try localDoc.encoded().write(to: url, options: .atomic)

            let beforeCount = events.all().count
            _ = await engine.syncAll()
            let newEvents = Array(events.all().dropFirst(beforeCount))
            let pulledDocEvents = newEvents.filter { if case .documentPulled = $0 { return true }; return false }
            let conflictEvents = newEvents.filter { if case .conflictCreated = $0 { return true }; return false }
            check(conflictEvents.count == 1, "pull conflict emits conflictCreated")
            check(pulledDocEvents.isEmpty, "local-first conflict does not emit documentPulled")

            let localOnDisk = try MarginsDocument.decode(Data(contentsOf: url))
            check(localOnDisk.html.contains("Local typing"), "pull conflict keeps local file untouched")
            let conflictFilename = await engine.currentIndex().entry(for: doc.id)?.conflictFilename
            check(conflictFilename != nil, "pull conflict records conflict filename")
            if let conflictFilename {
                let conflictDoc = try MarginsDocument.decode(Data(contentsOf: dir.appendingPathComponent(conflictFilename)))
                check(conflictDoc.html.contains("Remote revision"), "pull conflict writes remote revision to conflict copy")
                check(conflictDoc.id != doc.id, "conflict copy gets a fresh doc ID so it never aliases the original entry")
            }

            // Editing and pushing while in .conflict must preserve .conflict and not overwrite remote.
            var moreLocal = localDoc
            moreLocal.snapshot(html: "<h1>Essay</h1><p>More local typing during conflict</p>", slug: "local2", author: .you)
            try moreLocal.encoded().write(to: url, options: .atomic)
            _ = await engine.pushDocument(at: url)
            let entryAfterPush = await engine.currentIndex().entry(for: doc.id)
            check(entryAfterPush?.state == .conflict, "pushDocument preserves .conflict state")
            let remoteAfterPush = try MarginsDocument.decode(try await backend.download(fileID: driveID))
            check(remoteAfterPush.html.contains("Remote revision"), "pushDocument in .conflict does not overwrite remote")

            // A second remote revision while still in .conflict updates the existing conflict copy in place.
            var remoteDoc2 = remoteDoc
            remoteDoc2.snapshot(html: "<h1>Essay</h1><p>Remote revision 2</p>", slug: "remote2", author: .you)
            _ = try await backend.updateRemote(fileID: driveID, doc: remoteDoc2)
            _ = await engine.syncAll()
            let conflictFiles = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == MarginsDocument.fileExtension && $0.lastPathComponent.contains("(Conflict on ") }
            check(conflictFiles.count == 1, "subsequent remote revisions in .conflict update existing conflict copy instead of duplicating")
            if let onlyConflict = conflictFiles.first {
                let updatedConflict = try MarginsDocument.decode(Data(contentsOf: onlyConflict))
                check(updatedConflict.html.contains("Remote revision 2"), "existing conflict copy reflects latest remote revision")
            }

            // scanLocalLibrary and clearConflict keep the original entry bound to Essay.margins.
            _ = await engine.scanLocalLibrary()
            let scannedFilename = await engine.currentIndex().entry(for: doc.id)?.filename
            check(scannedFilename == "Essay.margins", "scanLocalLibrary keeps original filename")
            await engine.clearConflict(for: doc.id)
            let stateAfterClear = await engine.currentIndex().entry(for: doc.id)?.state
            check(stateAfterClear == .pendingUpload, "clearConflict marks modified local file pendingUpload")
        } catch {
            check(false, "pull conflict regression test threw \(error)")
        }

        // 3. Edits saved during an in-flight pushEntry upload trigger a follow-up push
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-inflight-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            var docV1 = MarginsDocument()
            docV1.snapshot(html: "<h1>Live</h1><p>Version 1</p>", slug: "v1", author: .you)
            var docV2 = docV1
            docV2.snapshot(html: "<h1>Live</h1><p>Version 2 saved mid-upload</p>", slug: "v2", author: .you)
            let url = dir.appendingPathComponent("Live.margins")
            try docV1.encoded().write(to: url, options: .atomic)
            let v2Data = try docV2.encoded()

            let inner = InMemorySyncBackend()
            let engineBox = LockedEngineBox()
            let hookBackend = MidUploadHookBackend(inner: inner) {
                try? v2Data.write(to: url, options: .atomic)
                if let eng = engineBox.get() {
                    _ = await eng.pushDocument(at: url)
                }
            }
            let engine = SyncEngine(
                backend: hookBackend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "Studio.local"
            )
            engineBox.set(engine)

            let status = await engine.pushDocument(at: url)
            if case .synced = status { check(true, "in-flight edit push settles to synced") } else { check(false, "expected synced, got \(status)") }
            let uploads = await hookBackend.totalUploads()
            check(uploads == 2, "mid-upload disk edit triggers a follow-up upload (got \(uploads))")
            let entry = await engine.currentIndex().entry(for: docV1.id)
            check(entry?.lastSyncedContentHash == SyncEngine.sha256Hex(v2Data), "index records hash of newer Version 2")
            if let driveID = entry?.driveFileId {
                let remoteData = try await inner.download(fileID: driveID)
                let remoteDoc = try MarginsDocument.decode(remoteData)
                check(remoteDoc.html.contains("Version 2 saved mid-upload"), "remote backend contains newer edit saved mid-upload")
            } else {
                check(false, "expected driveFileId after follow-up upload")
            }
        } catch {
            check(false, "in-flight upload regression test threw \(error)")
        }

        // 4. willWriteLocalFile marks self-writes on FileChangeWatcher so clean pulls don't double-reload
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-selfwrite-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            var doc = MarginsDocument()
            doc.snapshot(html: "<h1>Watch</h1><p>Initial</p>", slug: "init", author: .you)
            let url = dir.appendingPathComponent("Watch.margins")
            try doc.encoded().write(to: url, options: .atomic)

            let watcherFired = LockedFlag(false)
            let watcher = FileChangeWatcher(debounceInterval: 0.05) { _ in
                watcherFired.set(true)
            }
            watcher.watch(url)
            defer { watcher.stop() }

            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "Studio.local"
            )
            await engine.setWillWriteLocalFile { writtenURL, data in
                if writtenURL.standardizedFileURL == url.standardizedFileURL {
                    watcher.markSelfWrite(data)
                }
            }

            _ = await engine.syncAll()
            let driveID = await engine.currentIndex().entry(for: doc.id)!.driveFileId!
            var remoteDoc = doc
            remoteDoc.snapshot(html: "<h1>Watch</h1><p>Pulled cleanly</p>", slug: "remote", author: .you)
            _ = try await backend.updateRemote(fileID: driveID, doc: remoteDoc)

            _ = await engine.syncAll()
            try await Task.sleep(nanoseconds: 150_000_000)
            check(!watcherFired.get(), "willWriteLocalFile prevents FileChangeWatcher from firing a duplicate reload")
        } catch {
            check(false, "self-write watcher regression test threw \(error)")
        }

        // 5. Local save landing during prepareLocalOverwrite triggers conflict instead of overwriting local save
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-toctou-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            var doc = MarginsDocument()
            doc.snapshot(html: "<h1>Race</h1><p>Base</p>", slug: "base", author: .you)
            let url = dir.appendingPathComponent("Race.margins")
            try doc.encoded().write(to: url, options: .atomic)

            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "Studio.local"
            )
            _ = await engine.syncAll()
            let driveID = await engine.currentIndex().entry(for: doc.id)!.driveFileId!

            var remoteDoc = doc
            remoteDoc.snapshot(html: "<h1>Race</h1><p>Remote update</p>", slug: "remote", author: .you)
            _ = try await backend.updateRemote(fileID: driveID, doc: remoteDoc)

            var lateLocal = doc
            lateLocal.snapshot(html: "<h1>Race</h1><p>Saved mid-hop</p>", slug: "late", author: .you)
            let lateLocalData = try lateLocal.encoded()
            await engine.setPrepareLocalOverwrite { _, _, _ in
                try? lateLocalData.write(to: url, options: .atomic)
                return true
            }

            _ = await engine.syncAll()
            let diskAfter = try MarginsDocument.decode(Data(contentsOf: url))
            check(diskAfter.html.contains("Saved mid-hop"), "re-hash before write preserves local save that landed during async hop")
            let stateAfterRace = await engine.currentIndex().entry(for: doc.id)?.state
            check(stateAfterRace == .conflict, "mid-hop local save routes to local-first conflict")
        } catch {
            check(false, "TOCTOU pull regression test threw \(error)")
        }

        // 6. Push-side conflict keeps local file intact and writes remote copy with fresh doc ID
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-sync-push-conflict-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let backend = InMemorySyncBackend()
            var doc = MarginsDocument()
            doc.snapshot(html: "<h1>PushConflict</h1><p>Base</p>", slug: "base", author: .you)
            let url = dir.appendingPathComponent("PushConflict.margins")
            try doc.encoded().write(to: url, options: .atomic)

            let engine = SyncEngine(
                backend: backend,
                documentsFolder: dir,
                indexURL: dir.appendingPathComponent("sync-index.json"),
                hostName: "Studio.local"
            )
            _ = await engine.syncAll()
            let driveID = await engine.currentIndex().entry(for: doc.id)!.driveFileId!

            var remoteDoc = doc
            remoteDoc.snapshot(html: "<h1>PushConflict</h1><p>Remote newer</p>", slug: "remote", author: .you)
            _ = try await backend.updateRemote(fileID: driveID, doc: remoteDoc)

            var localDoc = doc
            localDoc.snapshot(html: "<h1>PushConflict</h1><p>Local newer</p>", slug: "local", author: .you)
            try localDoc.encoded().write(to: url, options: .atomic)

            _ = await engine.pushDocument(at: url)
            let entry = await engine.currentIndex().entry(for: doc.id)
            check(entry?.state == .conflict, "push-side divergence sets .conflict")
            let diskAfter = try MarginsDocument.decode(Data(contentsOf: url))
            check(diskAfter.html.contains("Local newer"), "push-side conflict preserves local file on disk")
            if let conflictName = entry?.conflictFilename {
                let conflictDoc = try MarginsDocument.decode(Data(contentsOf: dir.appendingPathComponent(conflictName)))
                check(conflictDoc.html.contains("Remote newer") && conflictDoc.id != doc.id, "push-side conflict copy has remote text and fresh doc ID")
            } else {
                check(false, "push-side conflict records conflictFilename")
            }
        } catch {
            check(false, "push-side conflict regression test threw \(error)")
        }

        sem.signal()
    }
    sem.wait()
}
