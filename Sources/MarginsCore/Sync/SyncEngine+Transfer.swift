import Foundation

extension SyncEngine {
    // MARK: - Pull

    func performInitialPull(folderID: String, lazyDownload: Bool) async throws {
        let startToken = try await backend.getStartPageToken()
        let remoteFiles = try await backend.listFiles(folderID: folderID)
        for remote in remoteFiles where !remote.trashed && remote.name.hasSuffix(".\(MarginsDocument.fileExtension)") {
            try await reconcileRemoteFile(remote, lazyDownload: lazyDownload)
        }
        index.startPageToken = startToken
        persistIndex()
    }

    func performIncrementalPull(folderID: String, lazyDownload: Bool) async throws {
        guard let token = index.startPageToken else { return }
        let page = try await backend.listChanges(pageToken: token, folderID: folderID)
        for change in coalesceChanges(page.changes) {
            if change.removed {
                handleRemoteRemoval(fileID: change.fileId)
                continue
            }
            guard let remote = change.file,
                  !remote.trashed,
                  remote.name.hasSuffix(".\(MarginsDocument.fileExtension)") else { continue }
            try await reconcileRemoteFile(remote, lazyDownload: lazyDownload)
        }
        index.startPageToken = page.newStartPageToken
        persistIndex()
    }

    private func coalesceChanges(_ changes: [RemoteChange]) -> [RemoteChange] {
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

    private func handleRemoteRemoval(fileID: String) {
        guard let entry = index.entry(forDriveFileId: fileID) else { return }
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

    func reconcileRemoteFile(_ remote: RemoteFile, lazyDownload: Bool) async throws {
        let existingEntry = remote.docID.flatMap { index.entry(for: $0) } ?? index.entry(forDriveFileId: remote.id)

        if var entry = existingEntry,
           let rev = remote.headRevisionId,
           entry.lastSyncedRevision == rev {
            if entry.filename != remote.name, entry.state == .synced {
                renameLocalFile(entry: &entry, to: remote.name)
                index.setEntry(entry)
            }
            return
        }

        if existingEntry == nil, lazyDownload, let docID = remote.docID {
            recordCloudOnlyEntry(remote: remote, docID: docID)
            return
        }

        let file = try SyncDocument(await backend.download(fileID: remote.id)) { remote.docID ?? existingEntry?.docID }
        let remoteData = file.data
        let remoteDoc = file.document
        let remoteHash = Self.sha256Hex(remoteData)
        let docID = remote.docID ?? remoteDoc.id

        if var entry = index.entry(for: docID) {
            try applyRemoteUpdate(
                entry: &entry,
                docID: docID,
                remote: remote,
                remoteData: remoteData,
                remoteDoc: remoteDoc,
                remoteHash: remoteHash
            )
        } else {
            try writeNewRemoteDocument(
                docID: docID,
                remote: remote,
                remoteData: remoteData,
                remoteDoc: remoteDoc,
                remoteHash: remoteHash
            )
        }
    }

    private func recordCloudOnlyEntry(remote: RemoteFile, docID: UUID) {
        let title = (remote.name as NSString).deletingPathExtension
        let entry = SyncEntry(
            docID: docID,
            driveFileId: remote.id,
            lastSyncedRevision: remote.headRevisionId,
            lastSyncedContentHash: nil,
            filename: remote.name,
            title: title,
            modifiedAt: remote.modifiedTime ?? now(),
            state: .cloudOnly
        )
        index.setEntry(entry)
    }

    private func applyRemoteUpdate(
        entry: inout SyncEntry,
        docID: UUID,
        remote: RemoteFile,
        remoteData: Data,
        remoteDoc: MarginsDocument,
        remoteHash: String
    ) throws {
        let localURL = entry.localURL(in: documentsFolder)
        let localData = try? Data(contentsOf: localURL)
        let localHash = localData.map(Self.sha256Hex)

        if localHash == remoteHash {
            entry.driveFileId = remote.id
            entry.lastSyncedRevision = remote.headRevisionId
            entry.lastSyncedContentHash = remoteHash
            entry.title = remoteDoc.title
            entry.modifiedAt = remote.modifiedTime ?? entry.modifiedAt
            entry.state = .synced
            index.setEntry(entry)
            return
        }

        let hasUnsyncedLocalEdits = localData != nil && localHash != entry.lastSyncedContentHash
        if hasUnsyncedLocalEdits, let localData {
            try recordRemoteConflict(
                entry: &entry,
                docID: docID,
                localURL: localURL,
                localData: localData,
                localTitle: entry.title,
                remoteFileID: remote.id,
                remoteRev: remote.headRevisionId,
                remoteModified: remote.modifiedTime,
                remoteData: remoteData,
                remoteDoc: remoteDoc,
                remoteHash: remoteHash
            )
            return
        }

        if entry.filename != remote.name {
            renameLocalFile(entry: &entry, to: remote.name)
        }
        let targetURL = entry.localURL(in: documentsFolder)
        try remoteData.write(to: targetURL, options: .atomic)
        Self.regenerateMarkdown(for: remoteDoc, at: targetURL)
        entry.driveFileId = remote.id
        entry.lastSyncedRevision = remote.headRevisionId
        entry.lastSyncedContentHash = remoteHash
        entry.title = remoteDoc.title
        entry.modifiedAt = remote.modifiedTime ?? now()
        entry.state = .synced
        index.setEntry(entry)
        onEvent?(.documentPulled(docID: docID, url: targetURL))
    }

    private func writeNewRemoteDocument(
        docID: UUID,
        remote: RemoteFile,
        remoteData: Data,
        remoteDoc: MarginsDocument,
        remoteHash: String
    ) throws {
        let targetURL = uniqueLocalURL(preferredName: remote.name)
        try FileManager.default.createDirectory(at: documentsFolder, withIntermediateDirectories: true)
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

    // MARK: - Push

    func pushEntry(_ entry: SyncEntry, folderID: String) async throws {
        let localURL = entry.localURL(in: documentsFolder)
        let file: SyncDocument
        do { file = try SyncDocument.load(at: localURL, index: index) }
        catch is DecodingError { return }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
        let localData = file.data
        let localDoc = file.document
        guard localDoc.id == entry.docID else { return }
        let localHash = Self.sha256Hex(localData)

        if try await detectAndResolvePushConflict(
            entry: entry,
            localURL: localURL,
            localData: localData,
            localTitle: localDoc.title,
            localHash: localHash
        ) {
            return
        }

        let uploaded = try await backend.upload(
            data: localData,
            name: entry.filename,
            docID: entry.docID,
            folderID: folderID,
            existingFileID: entry.driveFileId
        )

        var updated = entry
        updated.driveFileId = uploaded.id
        updated.lastSyncedRevision = uploaded.headRevisionId
        updated.lastSyncedContentHash = localHash
        updated.title = localDoc.title
        updated.modifiedAt = uploaded.modifiedTime ?? now()
        updated.state = .synced
        index.setEntry(updated)
    }

    private func detectAndResolvePushConflict(
        entry: SyncEntry,
        localURL: URL,
        localData: Data,
        localTitle: String,
        localHash: String
    ) async throws -> Bool {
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

        var updated = entry
        try recordRemoteConflict(
            entry: &updated,
            docID: entry.docID,
            localURL: localURL,
            localData: localData,
            localTitle: localTitle,
            remoteFileID: fileID,
            remoteRev: remoteRev,
            remoteModified: remoteMeta.modifiedTime,
            remoteData: remoteData,
            remoteDoc: remote.document,
            remoteHash: remoteHash
        )
        return true
    }

    private func recordRemoteConflict(
        entry: inout SyncEntry,
        docID: UUID,
        localURL: URL,
        localData: Data,
        localTitle: String,
        remoteFileID: String,
        remoteRev: String?,
        remoteModified: Date?,
        remoteData: Data,
        remoteDoc: MarginsDocument,
        remoteHash: String
    ) throws {
        let conflictURL = try writeConflictCopy(localData: localData, title: localTitle)
        try remoteData.write(to: localURL, options: .atomic)
        Self.regenerateMarkdown(for: remoteDoc, at: localURL)
        entry.driveFileId = remoteFileID
        entry.lastSyncedRevision = remoteRev
        entry.lastSyncedContentHash = remoteHash
        entry.title = remoteDoc.title
        entry.modifiedAt = remoteModified ?? now()
        entry.state = .conflict
        entry.conflictFilename = conflictURL.lastPathComponent
        index.setEntry(entry)
        onEvent?(.conflictCreated(docID: docID, localURL: localURL, conflictURL: conflictURL))
        onEvent?(.documentPulled(docID: docID, url: localURL))
    }
}
