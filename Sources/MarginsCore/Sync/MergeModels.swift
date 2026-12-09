import Foundation

/// How `DocumentMerger` established the common ancestor for a merge.
public enum AncestorSource: String, Codable, Equatable, Sendable {
    case baseCache
    case sharedVersion
    case twoWayFallback
}

/// Word-level diff span between local and remote versions of a conflicting block.
public struct DiffSpan: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case unchanged
        case removed
        case added
    }

    public var kind: Kind
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

/// A single unresolved overlapping block divergence produced by `DocumentMerger`.
public struct ConflictHunk: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// 0-based top-level block index in `mergedDocument.html`.
    public var blockIndex: Int
    public var baseHTML: String?
    public var localHTML: String?
    public var remoteHTML: String?
    /// Precomputed word-level diff spans from `localHTML` to `remoteHTML` for UI highlights.
    public var wordDiffMetadata: [DiffSpan]

    public init(id: UUID = UUID(),
                blockIndex: Int,
                baseHTML: String? = nil,
                localHTML: String? = nil,
                remoteHTML: String? = nil,
                wordDiffMetadata: [DiffSpan] = []) {
        self.id = id
        self.blockIndex = blockIndex
        self.baseHTML = baseHTML
        self.localHTML = localHTML
        self.remoteHTML = remoteHTML
        self.wordDiffMetadata = wordDiffMetadata
    }
}

/// Outcome of a structured three-way (or fallback two-way) merge of `MarginsDocument`.
public struct MergeResult: Equatable, Sendable {
    public var mergedDocument: MarginsDocument
    public var conflicts: [ConflictHunk]
    public var usedAncestor: AncestorSource

    public init(mergedDocument: MarginsDocument, conflicts: [ConflictHunk], usedAncestor: AncestorSource) {
        self.mergedDocument = mergedDocument
        self.conflicts = conflicts
        self.usedAncestor = usedAncestor
    }

    public var isClean: Bool { conflicts.isEmpty }
}

/// Persistent sidecar state for unresolved sync conflicts, kept outside `.margins` body HTML.
public struct ConflictSidecar: Codable, Equatable, Sendable {
    public var docID: UUID
    public var remoteRevision: String?
    public var remoteModifiedAt: Date?
    public var remoteContentHash: String
    public var conflictFilename: String?
    public var hunks: [ConflictHunk]

    public init(docID: UUID,
                remoteRevision: String? = nil,
                remoteModifiedAt: Date? = nil,
                remoteContentHash: String,
                conflictFilename: String? = nil,
                hunks: [ConflictHunk]) {
        self.docID = docID
        self.remoteRevision = remoteRevision
        self.remoteModifiedAt = remoteModifiedAt
        self.remoteContentHash = remoteContentHash
        self.conflictFilename = conflictFilename
        self.hunks = hunks
    }
}
