import Foundation

extension SyncEngine {
    // MARK: - Pull

    func performInitialPull(folderID: String, lazyDownload: Bool) async throws {
        let startToken = try await backend.getStartPageToken()
        let remoteFiles = try await backend.listFiles(folderID: folderID)
        var deferredAny = false
        for remote in remoteFiles where !remote.trashed && remote.name.hasSuffix(".\(MarginsDocument.fileExtension)") {
            let reconciled = try await reconcileRemoteFile(remote, lazyDownload: lazyDownload)
            if !reconciled { deferredAny = true }
        }
        if !deferredAny {
            index.startPageToken = startToken
        }
        persistIndex()
    }

    func performIncrementalPull(folderID: String, lazyDownload: Bool) async throws {
        guard let token = index.startPageToken else { return }
        let page = try await backend.listChanges(pageToken: token, folderID: folderID)
        let coalesced = Self.coalesceChanges(page.changes)
        var deferredAny = false
        for change in coalesced {
            if change.removed {
                handleRemovedRemoteFile(fileId: change.fileId)
                continue
            }
            guard let remote = change.file,
                  !remote.trashed,
                  remote.name.hasSuffix(".\(MarginsDocument.fileExtension)") else { continue }
            let reconciled = try await reconcileRemoteFile(remote, lazyDownload: lazyDownload)
            if !reconciled { deferredAny = true }
        }
        if !deferredAny {
            index.startPageToken = page.newStartPageToken
        }
        persistIndex()
    }

    private static func coalesceChanges(_ changes: [RemoteChange]) -> [RemoteChange] {
        var latestByFileID: [String: RemoteChange] = [:]
        var orderedFileIDs: [String] = []
        for change in changes {
            if latestByFileID[change.fileId] == nil {
                orderedFileIDs.append(change.fileId)
            }
            latestByFileID[change.fileId] = change
        }
        return orderedFileIDs.compactMap { latestByFileID[$0] }
    }

    private func handleRemovedRemoteFile(fileId: String) {
        guard let entry = index.entry(forDriveFileId: fileId) else { return }
        let localURL = entry.localURL(in: documentsFolder)
        if !FileManager.default.fileExists(atPath: localURL.path) {
            index.removeEntry(for: entry.docID)
        } else {
            var detached = entry
            detached.driveFileId = nil
            detached.lastSyncedRevision = nil
            index.setEntry(detached)
        }
    }

    private func reconcileRemoteFile(_ remote: RemoteFile, lazyDownload: Bool) async throws -> Bool {
        let existingEntry = remote.docID.flatMap { index.entry(for: $0) } ?? index.entry(forDriveFileId: remote.id)

        // Already up to date on this revision: handle remote rename if needed.
        if var entry = existingEntry,
           let rev = remote.headRevisionId,
           entry.lastSyncedRevision == rev {
            if entry.filename != remote.name, entry.state == .synced {
                renameLocalFile(entry: &entry, to: remote.name)
                index.setEntry(entry)
            }
            return true
        }

        // New remote document not yet on disk.
        if existingEntry == nil, lazyDownload, let docID = remote.docID {
            let entry = SyncEntry(
                docID: docID,
                driveFileId: remote.id,
                lastSyncedRevision: remote.headRevisionId,
                lastSyncedContentHash: nil,
                filename: remote.name,
                title: (remote.name as NSString).deletingPathExtension,
                modifiedAt: remote.modifiedTime ?? now(),
                state: .cloudOnly
            )
            index.setEntry(entry)
            return true
        }

        // Skip downloading when a clean local file is currently open with unsaved edits.
        if let entry = existingEntry, let canOverwrite = canOverwriteLocalFile {
            let localURL = entry.localURL(in: documentsFolder)
            let localData = try? Data(contentsOf: localURL)
            let localHash = localData.map(Self.sha256Hex)
            let hasUnsyncedLocalEdits = localData != nil && localHash != entry.lastSyncedContentHash
            if !hasUnsyncedLocalEdits, !(await canOverwrite(entry.docID, localURL)) {
                return false
            }
        }

        let file = try SyncDocument(await backend.download(fileID: remote.id)) { remote.docID ?? existingEntry?.docID }
        let remoteData = file.data
        let remoteDoc = file.document
        let remoteHash = Self.sha256Hex(remoteData)
        let docID = remote.docID ?? remoteDoc.id

        if let entry = index.entry(for: docID) {
            return try await reconcileExistingEntry(entry, remote: remote, remoteData: remoteData, remoteDoc: remoteDoc, remoteHash: remoteHash)
        } else {
            try await saveNewRemoteDocument(docID: docID, remote: remote, remoteData: remoteData, remoteDoc: remoteDoc, remoteHash: remoteHash)
            return true
        }
    }

    private func reconcileExistingEntry(_ existing: SyncEntry,
                                        remote: RemoteFile,
                                        remoteData: Data,
                                        remoteDoc: MarginsDocument,
                                        remoteHash: String) async throws -> Bool {
        var entry = existing
        let localURL = entry.localURL(in: documentsFolder)
        let localData = try? Data(contentsOf: localURL)
        let localHash = localData.map(Self.sha256Hex)

        if localHash == remoteHash {
            markEntrySyncedFromRemote(&entry, remote: remote, remoteDoc: remoteDoc, remoteHash: remoteHash)
            return true
        }

        let hasUnsyncedLocalEdits = localData != nil && localHash != entry.lastSyncedContentHash
        if hasUnsyncedLocalEdits {
            try applyConflict(
                entry: entry,
                localURL: localURL,
                conflictTitle: entry.title,
                remoteID: remote.id,
                remoteRev: remote.headRevisionId,
                remoteModified: remote.modifiedTime,
                remoteData: remoteData,
                remoteDoc: remoteDoc,
                remoteHash: remoteHash
            )
            return true
        }

        guard let proceed = try await prepareAndVerifyOverwrite(
            entry: &entry,
            localURL: localURL,
            localHash: localHash,
            remote: remote,
            remoteData: remoteData,
            remoteDoc: remoteDoc,
            remoteHash: remoteHash
        ) else {
            return false
        }
        guard proceed else { return true }

        // Clean remote update.
        if entry.filename != remote.name {
            renameLocalFile(entry: &entry, to: remote.name)
        }
        let targetURL = entry.localURL(in: documentsFolder)
        try remoteData.write(to: targetURL, options: .atomic)
        Self.regenerateMarkdown(for: remoteDoc, at: targetURL)
        markEntrySyncedFromRemote(&entry, remote: remote, remoteDoc: remoteDoc, remoteHash: remoteHash)
        onEvent?(.documentPulled(docID: entry.docID, url: targetURL))
        return true
    }

    private func markEntrySyncedFromRemote(_ entry: inout SyncEntry,
                                           remote: RemoteFile,
                                           remoteDoc: MarginsDocument,
                                           remoteHash: String) {
        entry.driveFileId = remote.id
        entry.lastSyncedRevision = remote.headRevisionId
        entry.lastSyncedContentHash = remoteHash
        entry.title = remoteDoc.title
        entry.modifiedAt = remote.modifiedTime ?? now()
        entry.state = .synced
        index.setEntry(entry)
    }

    /// Returns `nil` to defer, `false` if already handled (synced or conflicted), or `true` to write `remoteData`.
    private func prepareAndVerifyOverwrite(entry: inout SyncEntry,
                                           localURL: URL,
                                           localHash: String?,
                                           remote: RemoteFile,
                                           remoteData: Data,
                                           remoteDoc: MarginsDocument,
                                           remoteHash: String) async throws -> Bool? {
        let plannedTargetURL = entry.filename == remote.name ? localURL : uniqueLocalURL(preferredName: remote.name)
        if let prepare = prepareLocalOverwrite {
            guard await prepare(entry.docID, plannedTargetURL, remoteData) else { return nil }
        } else {
            if let canOverwrite = canOverwriteLocalFile, !(await canOverwrite(entry.docID, localURL)) {
                return nil
            }
            await willWriteLocalFile?(plannedTargetURL, remoteData)
        }

        // Re-hash disk after async hops in case a local save landed while suspended.
        let latestLocalData = try? Data(contentsOf: localURL)
        let latestLocalHash = latestLocalData.map(Self.sha256Hex)
        guard latestLocalHash != localHash else { return true }

        if let latestLocalData {
            await willWriteLocalFile?(localURL, latestLocalData)
        }
        if latestLocalHash == remoteHash {
            markEntrySyncedFromRemote(&entry, remote: remote, remoteDoc: remoteDoc, remoteHash: remoteHash)
            return false
        }
        if latestLocalData != nil {
            try applyConflict(
                entry: entry,
                localURL: localURL,
                conflictTitle: entry.title,
                remoteID: remote.id,
                remoteRev: remote.headRevisionId,
                remoteModified: remote.modifiedTime,
                remoteData: remoteData,
                remoteDoc: remoteDoc,
                remoteHash: remoteHash
            )
            return false
        }
        return true
    }

    private func saveNewRemoteDocument(docID: UUID,
                                       remote: RemoteFile,
                                       remoteData: Data,
                                       remoteDoc: MarginsDocument,
                                       remoteHash: String) async throws {
        let targetURL = uniqueLocalURL(preferredName: remote.name)
        try FileManager.default.createDirectory(at: documentsFolder, withIntermediateDirectories: true)
        await willWriteLocalFile?(targetURL, remoteData)
        try remoteData.write(to: targetURL, options: .atomic)
        Self.regenerateMarkdown(for: remoteDoc, at: targetURL)
        let entry = SyncEntry(
            docID: docID,
            driveFileId: remote.id,
            lastSyncedRevision: remote.headRevisionId,
            lastSyncedContentHash: remoteHash,
            filename: targetURL.lastPathComponent,
            title: remoteDoc.title,
            modifiedAt: remote.modifiedTime ?? now(),
            state: .synced
        )
        index.setEntry(entry)
        onEvent?(.documentPulled(docID: docID, url: targetURL))
    }

    private func applyConflict(entry: SyncEntry,
                               localURL: URL,
                               conflictTitle: String,
                               remoteID: String?,
                               remoteRev: String?,
                               remoteModified: Date?,
                               remoteData: Data,
                               remoteDoc: MarginsDocument,
                               remoteHash: String) throws {
        // Keep the local document in place and save the remote version as a distinct conflict copy
        // with a fresh doc ID so scanLibrary and future pushes never alias it to the original entry.
        // If already in .conflict with an existing conflict copy on disk, update that copy in place
        // rather than proliferating a new document for every subsequent remote revision.
        var conflictDoc = remoteDoc
        let conflictURL: URL
        let updatingExisting: Bool
        if entry.state == .conflict,
           let existingName = entry.conflictFilename,
           case let existingURL = documentsFolder.appendingPathComponent(existingName),
           let existingData = try? Data(contentsOf: existingURL),
           let existingDoc = try? MarginsDocument.decode(existingData),
           existingDoc.id != entry.docID {
            conflictDoc.id = existingDoc.id
            let conflictData = try conflictDoc.encoded()
            try conflictData.write(to: existingURL, options: .atomic)
            conflictURL = existingURL
            updatingExisting = true
        } else {
            conflictDoc.id = UUID()
            let conflictData = try conflictDoc.encoded()
            conflictURL = try writeConflictCopy(data: conflictData, title: conflictTitle)
            updatingExisting = false
        }
        Self.regenerateMarkdown(for: conflictDoc, at: conflictURL)

        var updated = entry
        if let remoteID { updated.driveFileId = remoteID }
        updated.lastSyncedRevision = remoteRev
        updated.lastSyncedContentHash = remoteHash
        updated.modifiedAt = remoteModified ?? now()
        updated.state = .conflict
        updated.conflictFilename = conflictURL.lastPathComponent
        index.setEntry(updated)
        if !updatingExisting {
            onEvent?(.conflictCreated(docID: entry.docID, localURL: localURL, conflictURL: conflictURL))
        }
    }

    // MARK: - Push

    func pushEntry(_ entry: SyncEntry, folderID: String) async throws {
        guard entry.state != .conflict else { return }
        let localURL = entry.localURL(in: documentsFolder)
        let file: SyncDocument
        do { file = try SyncDocument.load(at: localURL, index: index) }
        catch is DecodingError { return }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
        let localData = file.data
        let localDoc = file.document
        guard localDoc.id == entry.docID else { return }
        let localHash = Self.sha256Hex(localData)

        if try await resolveRemoteConflictBeforePush(entry: entry, localURL: localURL, localData: localData, localDoc: localDoc, localHash: localHash) {
            return
        }

        let uploaded = try await backend.upload(
            data: localData,
            name: entry.filename,
            docID: entry.docID,
            folderID: folderID,
            existingFileID: entry.driveFileId
        )

        let diskHash = (try? Data(contentsOf: localURL)).map(Self.sha256Hex)
        let unchangedOnDisk = (diskHash == localHash)

        var updated = index.entry(for: entry.docID) ?? entry
        updated.driveFileId = uploaded.id
        updated.lastSyncedRevision = uploaded.headRevisionId
        updated.lastSyncedContentHash = localHash
        if unchangedOnDisk {
            updated.title = localDoc.title
            updated.modifiedAt = uploaded.modifiedTime ?? now()
            updated.state = .synced
        } else {
            updated.state = .pendingUpload
            pendingFollowUpPushURLs.insert(localURL.standardizedFileURL)
        }
        index.setEntry(updated)
    }

    func drainPendingFollowUpPushes(folderID: String) async throws {
        var attempts = 0
        while !pendingFollowUpPushURLs.isEmpty, attempts < 8 {
            attempts += 1
            var remaining = Array(pendingFollowUpPushURLs)
            pendingFollowUpPushURLs.removeAll()
            while let url = remaining.first {
                remaining.removeFirst()
                do {
                    try await pushPendingURL(url, folderID: folderID)
                } catch {
                    pendingFollowUpPushURLs.insert(url)
                    for pending in remaining { pendingFollowUpPushURLs.insert(pending) }
                    throw error
                }
            }
        }
    }

    private func pushPendingURL(_ url: URL, folderID: String) async throws {
        let file: SyncDocument
        do { file = try SyncDocument.load(at: url, index: index) }
        catch is DecodingError { return }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
        let doc = file.document
        let hash = Self.sha256Hex(file.data)
        let filename = url.lastPathComponent
        var entry = index.entry(for: doc.id) ?? SyncEntry(
            docID: doc.id,
            filename: filename,
            title: doc.title,
            modifiedAt: now(),
            state: .pendingUpload
        )
        entry.filename = filename
        entry.title = doc.title
        entry.modifiedAt = now()
        if entry.state == .conflict {
            index.setEntry(entry)
            persistIndex()
            return
        }
        if entry.lastSyncedContentHash == hash && entry.driveFileId != nil && entry.state == .synced {
            return
        }
        entry.state = .pendingUpload
        index.setEntry(entry)
        persistIndex()
        try await pushEntry(entry, folderID: folderID)
    }

    /// Returns `true` if a remote conflict was detected and resolved locally (skipping upload).
    private func resolveRemoteConflictBeforePush(entry: SyncEntry,
                                                 localURL: URL,
                                                 localData: Data,
                                                 localDoc: MarginsDocument,
                                                 localHash: String) async throws -> Bool {
        // V1 conflict check: before uploading over an existing Drive file, verify headRevisionId.
        guard let fileID = entry.driveFileId,
              let expectedRev = entry.lastSyncedRevision,
              let remoteMeta = try await backend.getMetadata(fileID: fileID),
              !remoteMeta.trashed,
              let remoteRev = remoteMeta.headRevisionId,
              remoteRev != expectedRev else {
            return false
        }

        let remote = try SyncDocument(await backend.download(fileID: fileID)) { entry.docID }
        let remoteData = remote.data
        let remoteHash = Self.sha256Hex(remoteData)
        guard remoteHash != localHash else { return false }

        let remoteDoc = remote.document
        try applyConflict(
            entry: entry,
            localURL: localURL,
            conflictTitle: localDoc.title,
            remoteID: nil,
            remoteRev: remoteRev,
            remoteModified: remoteMeta.modifiedTime,
            remoteData: remoteData,
            remoteDoc: remoteDoc,
            remoteHash: remoteHash
        )
        return true
    }
}
