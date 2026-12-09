import Foundation

extension SyncEngine {
    /// Returns the persisted conflict sidecar for `docID`, if unresolved hunks exist.
    public func conflictSidecar(for docID: UUID) -> ConflictSidecar? {
        baseStore.loadConflict(for: docID)
    }

    /// Commits a manually resolved conflict document, removes the conflict sidecar and raw
    /// conflict copy, updates the base cache, and pushes immediately.
    @discardableResult
    public func completeConflictResolution(for docID: UUID, resolvedDocument: MarginsDocument) async throws -> SyncStatus {
        guard var entry = index.entry(for: docID) else {
            throw SyncError.invalidResponse("Document not found in sync index.")
        }
        let localURL = entry.localURL(in: documentsFolder)
        var finalDoc = resolvedDocument
        finalDoc.snapshot(
            html: resolvedDocument.html,
            slug: "resolved sync conflict",
            author: .you,
            detail: "Resolved sync conflict",
            at: now()
        )
        let data = try finalDoc.encoded()
        await willWriteLocalFile?(localURL, data)
        try data.write(to: localURL, options: .atomic)
        Self.regenerateMarkdown(for: finalDoc, at: localURL)

        removeConflictCopyIfPresent(for: entry)
        baseStore.promoteConflictRemoteBase(for: docID)
        baseStore.removeConflict(for: docID)

        entry.conflictFilename = nil
        entry.title = finalDoc.title
        entry.modifiedAt = now()
        entry.state = .pendingUpload
        index.setEntry(entry)
        persistIndex()
        onEvent?(.conflictsUpdated(docID: docID, hunks: []))

        return await pushDocument(at: localURL)
    }

    /// Attempts a structured three-way merge when local and remote revisions diverge.
    /// Returns `true` if handled, or `false` if deferred because the open window has unsaved edits.
    @discardableResult
    func mergeDivergence(entry: SyncEntry,
                         localURL: URL,
                         localDoc: MarginsDocument,
                         conflictTitle: String,
                         remoteID: String?,
                         remoteRev: String?,
                         remoteModified: Date?,
                         remoteData: Data,
                         remoteDoc: MarginsDocument,
                         remoteHash: String) async throws -> Bool {
        if let check = canOverwriteLocalFile, !(await check(entry.docID, localURL)) {
            return false
        }
        let cachedBase = baseStore.loadBase(for: entry.docID)
        let result = DocumentMerger.merge(base: cachedBase, local: localDoc, remote: remoteDoc)

        if result.isClean {
            try await applyCleanAutoMerge(
                entry: entry,
                localURL: localURL,
                mergedDoc: result.mergedDocument,
                remoteID: remoteID,
                remoteRev: remoteRev,
                remoteModified: remoteModified,
                remoteData: remoteData,
                remoteHash: remoteHash
            )
        } else {
            try await applyConflictingMerge(
                entry: entry,
                localURL: localURL,
                mergedDoc: result.mergedDocument,
                hunks: result.conflicts,
                conflictTitle: conflictTitle,
                remoteID: remoteID,
                remoteRev: remoteRev,
                remoteModified: remoteModified,
                remoteData: remoteData,
                remoteDoc: remoteDoc,
                remoteHash: remoteHash
            )
        }
        return true
    }

    private func applyCleanAutoMerge(entry: SyncEntry,
                                     localURL: URL,
                                     mergedDoc: MarginsDocument,
                                     remoteID: String?,
                                     remoteRev: String?,
                                     remoteModified: Date?,
                                     remoteData: Data,
                                     remoteHash: String) async throws {
        var docWithVersion = mergedDoc
        docWithVersion.snapshot(
            html: mergedDoc.html,
            slug: "auto-merged sync",
            author: .you,
            detail: "Merged changes from Drive",
            at: now()
        )
        let mergedData = try docWithVersion.encoded()
        await willWriteLocalFile?(localURL, mergedData)
        try mergedData.write(to: localURL, options: .atomic)
        Self.regenerateMarkdown(for: docWithVersion, at: localURL)

        removeConflictCopyIfPresent(for: entry)
        baseStore.removeConflict(for: entry.docID)
        // Store the actual remote revision as base until the follow-up upload succeeds in pushEntry.
        baseStore.saveBase(remoteData, for: entry.docID)

        var updated = entry
        if let remoteID { updated.driveFileId = remoteID }
        updated.lastSyncedRevision = remoteRev
        updated.lastSyncedContentHash = remoteHash
        updated.title = docWithVersion.title
        updated.modifiedAt = remoteModified ?? now()
        updated.state = .pendingUpload
        updated.conflictFilename = nil
        index.setEntry(updated)
        pendingFollowUpPushURLs.insert(localURL.standardizedFileURL)

        onEvent?(.conflictsUpdated(docID: entry.docID, hunks: []))
        onEvent?(.documentAutoMerged(docID: entry.docID, url: localURL))
        onEvent?(.documentPulled(docID: entry.docID, url: localURL))
    }

    private func applyConflictingMerge(entry: SyncEntry,
                                       localURL: URL,
                                       mergedDoc: MarginsDocument,
                                       hunks: [ConflictHunk],
                                       conflictTitle: String,
                                       remoteID: String?,
                                       remoteRev: String?,
                                       remoteModified: Date?,
                                       remoteData: Data,
                                       remoteDoc: MarginsDocument,
                                       remoteHash: String) async throws {
        // Apply clean hunks to the canonical file while keeping local blocks for conflicting spans
        // (never embedding raw conflict-marker markup into .margins or .md).
        let mergedData = try mergedDoc.encoded()
        await willWriteLocalFile?(localURL, mergedData)
        try mergedData.write(to: localURL, options: .atomic)
        Self.regenerateMarkdown(for: mergedDoc, at: localURL)

        let (conflictURL, updatingExisting) = try writeOrUpdateConflictCopy(
            entry: entry,
            conflictTitle: conflictTitle,
            remoteDoc: remoteDoc
        )

        let sidecar = ConflictSidecar(
            docID: entry.docID,
            remoteRevision: remoteRev,
            remoteModifiedAt: remoteModified,
            remoteContentHash: remoteHash,
            conflictFilename: conflictURL.lastPathComponent,
            hunks: hunks
        )
        baseStore.saveConflict(sidecar)
        baseStore.saveConflictRemoteBase(remoteData, for: entry.docID)

        var updated = entry
        if let remoteID { updated.driveFileId = remoteID }
        updated.lastSyncedRevision = remoteRev
        updated.lastSyncedContentHash = remoteHash
        updated.title = mergedDoc.title
        updated.modifiedAt = remoteModified ?? now()
        updated.state = .conflict
        updated.conflictFilename = conflictURL.lastPathComponent
        index.setEntry(updated)

        if !updatingExisting {
            onEvent?(.conflictCreated(docID: entry.docID, localURL: localURL, conflictURL: conflictURL))
        }
        onEvent?(.conflictsUpdated(docID: entry.docID, hunks: hunks))
    }

    private func writeOrUpdateConflictCopy(entry: SyncEntry,
                                           conflictTitle: String,
                                           remoteDoc: MarginsDocument) throws -> (url: URL, updatingExisting: Bool) {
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
        return (conflictURL, updatingExisting)
    }

    /// Updates or creates the index entry for a local file and marks it `.pendingUpload`
    /// unless it is in `.conflict` or already synced with the same content hash.
    @discardableResult
    func stageLocalEntryForPush(doc: MarginsDocument, url: URL, hash: String) -> SyncEntry? {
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
            return nil
        }
        if entry.lastSyncedContentHash == hash && entry.driveFileId != nil && entry.state == .synced {
            return nil
        }
        entry.state = .pendingUpload
        index.setEntry(entry)
        persistIndex()
        return entry
    }

    func removeConflictCopyIfPresent(for entry: SyncEntry) {
        guard let name = entry.conflictFilename else { return }
        let conflictURL = documentsFolder.appendingPathComponent(name)
        let fm = FileManager.default
        try? fm.removeItem(at: conflictURL)
        let mdURL = conflictURL.deletingPathExtension().appendingPathExtension("md")
        try? fm.removeItem(at: mdURL)
        let assetsURL = conflictURL.deletingPathExtension().appendingPathExtension("assets")
        try? fm.removeItem(at: assetsURL)
    }
}
