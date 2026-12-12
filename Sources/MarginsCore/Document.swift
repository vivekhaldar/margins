import Foundation

/// On-disk `.margins` document: the HTML (including any pending tracked changes),
/// the instruction log, and the full version history.
public struct MarginsDocument: Codable, Equatable, Sendable {
    public static let fileExtension = "margins"
    public static let currentFormat = 2

    public var format: Int = MarginsDocument.currentFormat
    /// Stable identity; keys the agent's per-document workspace folder.
    public var id = UUID()
    public var html: String
    public var intents: [Intent]
    public var versions: [Version]
    public var nextStep: Int
    /// Images referenced from `html` / version snapshots, keyed by content hash.
    public var assets: [String: Asset] = [:]
    /// The author's project (e.g. a code repo) the agent works in. Nil = a private per-document workspace.
    public var projectFolder: String?
    public var annotations = DocumentAnnotations()
    public var annotationRuns: [AnnotationRun] = []

    public init(html: String = "", intents: [Intent] = [], versions: [Version] = [], nextStep: Int = 1) {
        self.html = html
        self.intents = intents
        self.versions = versions
        self.nextStep = nextStep
    }

    enum CodingKeys: String, CodingKey { case format, id, html, intents, versions, nextStep, assets, projectFolder, annotations, annotationRuns }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(Int.self, forKey: .format) ?? MarginsDocument.currentFormat
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        html = try c.decode(String.self, forKey: .html)
        intents = try c.decode([Intent].self, forKey: .intents)
        versions = try c.decode([Version].self, forKey: .versions)
        nextStep = try c.decode(Int.self, forKey: .nextStep)
        assets = try c.decodeIfPresent([String: Asset].self, forKey: .assets) ?? [:]
        projectFolder = try c.decodeIfPresent(String.self, forKey: .projectFolder)
        annotations = try c.decodeIfPresent(DocumentAnnotations.self, forKey: .annotations) ?? DocumentAnnotations()
        annotationRuns = try c.decodeIfPresent([AnnotationRun].self, forKey: .annotationRuns) ?? []
    }

    /// Title = text of the first non-empty heading (<h1>–<h6>), else "Untitled".
    public var title: String {
        guard let regex = try? NSRegularExpression(
            pattern: "<h([1-6])(?:\\s[^>]*)?>(.*?)</h\\1>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return "Untitled"
        }
        let nsHTML = html as NSString
        let range = NSRange(location: 0, length: nsHTML.length)
        for match in regex.matches(in: html, options: [], range: range) {
            let inner = nsHTML.substring(with: match.range(at: 2))
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "Untitled"
    }

    @discardableResult
    public mutating func snapshot(html: String, slug: String, author: Version.Author, detail: String = "",
                                  annotations: DocumentAnnotations? = nil,
                                  at date: Date = Date()) -> Version {
        self.html = html
        if let annotations { self.annotations = annotations.strippingRuns() }
        let v = Version(number: (versions.last?.number ?? 0) + 1, html: html, slug: slug,
                        author: author, detail: detail, createdAt: date)
        versions.append(v)
        return v
    }

    public static let compactEncodingThreshold = 64 * 1024

    /// Larger documents drop `.prettyPrinted` (while keeping `.sortedKeys` for deterministic
    /// sync hashing) to cut on-disk JSON size by ~30% and speed up serialization.
    public var prefersCompactEncoding: Bool {
        if html.utf8.count >= Self.compactEncodingThreshold { return true }
        if versions.count > 20 || intents.count > 40 || annotationRuns.count > 20 { return true }
        var totalVersionHTML = 0
        for version in versions {
            totalVersionHTML += version.html.utf8.count
            if totalVersionHTML >= Self.compactEncodingThreshold { return true }
        }
        return false
    }

    /// Strips duplicated per-version `annotations`/`annotationRuns`, removes duplicated
    /// `annotations.runs` (preserving any unseen runs on `self.annotationRuns`), and
    /// coalesces adjacent identical provenance spans. Returns `true` if anything changed.
    @discardableResult
    public mutating func compact() -> Bool {
        var changed = false
        var knownRunIDs = Set(annotationRuns.map(\.id))

        for index in versions.indices {
            if !versions[index].annotationRuns.isEmpty {
                for run in versions[index].annotationRuns where knownRunIDs.insert(run.id).inserted {
                    annotationRuns.append(run)
                }
                versions[index].annotationRuns = []
                changed = true
            }
            if !versions[index].annotations.fields.isEmpty {
                versions[index].annotations = DocumentAnnotations()
                changed = true
            }
        }

        if case .array(let embeddedRuns) = annotations.fields["runs"], !embeddedRuns.isEmpty {
            let recovered = Self.decodeEmbeddedRuns(embeddedRuns)
            for run in recovered where knownRunIDs.insert(run.id).inserted {
                annotationRuns.append(run)
            }
        }

        let compactedAnnotations = annotations.compacted()
        if compactedAnnotations != annotations {
            annotations = compactedAnnotations
            changed = true
        }
        return changed
    }

    private static func decodeEmbeddedRuns(_ records: [AnnotationValue]) -> [AnnotationRun] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid annotation date"))
        }
        let encoder = JSONEncoder()
        return records.compactMap { record in
            guard let data = try? encoder.encode(record) else { return nil }
            return try? decoder.decode(AnnotationRun.self, from: data)
        }
    }

    public func encoded() throws -> Data {
        var document = self
        document.format = max(document.format, Self.currentFormat)
        document.compact()
        let enc = JSONEncoder()
        enc.outputFormatting = document.prefersCompactEncoding ? [.sortedKeys] : [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(document)
    }

    public static func decode(_ data: Data) throws -> MarginsDocument {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(MarginsDocument.self, from: data)
    }
}

/// Which remote agent service runs a cloud intent. Cloud-only: never a local `ProviderKind`.
public enum CloudBackend: String, Codable, Equatable, CaseIterable, Sendable {
    case copilot
    case amp

    public var displayName: String {
        switch self {
        case .copilot: return "Copilot"
        case .amp: return "Amp"
        }
    }

    /// Provider attribution on intents and tracked-edit runs.
    public var providerName: String {
        switch self {
        case .copilot: return "Copilot Cloud"
        case .amp: return "Amp Cloud"
        }
    }

    /// Label for the link back to the remote run in inserted results.
    public var taskLinkTitle: String {
        switch self {
        case .copilot: return "Copilot Cloud Task"
        case .amp: return "Amp Thread"
        }
    }

    public static func isCloudProvider(_ provider: String) -> Bool {
        allCases.contains { $0.providerName == provider }
    }
}

public struct CloudTaskRef: Codable, Equatable, Sendable {
    public var repo: String
    public var baseRef: String
    public var taskID: String
    public var htmlURL: String
    public var sessionID: String?
    public var cloudState: String
    public var pullRequestURL: String?
    public var lastCheckedAt: Date?
    public var createPullRequest: Bool
    /// Why `createPullRequest` was chosen (decision model, policy, or fallback); nil in older documents.
    public var pullRequestReason: String?
    /// Block ID of the document paragraph when launched via direct `⌘↩` prompt.
    public var paragraphBlockID: String?
    /// Nil in documents written before Amp support; read through `resolvedBackend`.
    public var backend: CloudBackend?
    /// Model requested at launch, replaced by the one GitHub reports; nil = GitHub's default / unknown.
    public var model: String?

    public var resolvedBackend: CloudBackend { backend ?? .copilot }

    public init(
        repo: String,
        baseRef: String,
        taskID: String,
        htmlURL: String,
        sessionID: String? = nil,
        cloudState: String = "queued",
        pullRequestURL: String? = nil,
        lastCheckedAt: Date? = nil,
        createPullRequest: Bool = false,
        pullRequestReason: String? = nil,
        paragraphBlockID: String? = nil,
        backend: CloudBackend? = nil,
        model: String? = nil
    ) {
        self.repo = repo
        self.baseRef = baseRef
        self.taskID = taskID
        self.htmlURL = htmlURL
        self.sessionID = sessionID
        self.cloudState = cloudState
        self.pullRequestURL = pullRequestURL
        self.lastCheckedAt = lastCheckedAt
        self.createPullRequest = createPullRequest
        self.pullRequestReason = pullRequestReason
        self.paragraphBlockID = paragraphBlockID
        self.backend = backend
        self.model = model
    }
}

public struct Intent: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case instruction, edit }
    public enum Status: String, Codable, Sendable { case working, pending, reviewed, failed, done }

    public struct Refinement: Codable, Equatable, Sendable {
        public var text: String
        public var at: Date
        public init(text: String, at: Date = Date()) { self.text = text; self.at = at }
    }

    public var id: UUID
    public var kind: Kind
    public var step: Int
    public var text: String
    public var createdAt: Date
    public var status: Status
    public var summary: String
    public var notes: [String]
    public var refinements: [Refinement]
    public var provider: String
    public var error: String?
    /// Tool calls the agent made while working on this instruction (nil for one-shot runs).
    public var steps: [AgentStep]?
    /// Inline discussion: messages in one thread share an id and are anchored to `quote` in block `anchor`.
    public var thread: UUID?
    public var quote: String?
    public var anchor: String?
    /// Blocks the selection spanned when the thread started.
    public var focus: [String]?
    /// The agent's answer in an inline discussion.
    public var reply: String?
    /// Project files the agent created, changed or deleted while working on this (relative paths).
    public var files: [String]?
    /// Persisted reference to an asynchronous cloud agent run (Copilot task or Amp thread), if launched in the cloud.
    public var cloudTask: CloudTaskRef?

    public init(id: UUID = UUID(), kind: Kind = .instruction, step: Int, text: String, createdAt: Date = Date(),
                status: Status = .working, summary: String = "", notes: [String] = [],
                refinements: [Refinement] = [], provider: String = "", error: String? = nil,
                cloudTask: CloudTaskRef? = nil) {
        self.id = id
        self.kind = kind
        self.step = step
        self.text = text
        self.createdAt = createdAt
        self.status = status
        self.summary = summary
        self.notes = notes
        self.refinements = refinements
        self.provider = provider
        self.error = error
        self.cloudTask = cloudTask
    }
}

public struct Version: Codable, Equatable, Identifiable, Sendable {
    public enum Author: String, Codable, Sendable { case agent, you, review }
    public var id: UUID = UUID()
    public var number: Int
    public var html: String
    public var slug: String
    public var author: Author
    public var detail: String
    public var createdAt: Date
    public var annotations: DocumentAnnotations = DocumentAnnotations()
    public var annotationRuns: [AnnotationRun] = []

    enum CodingKeys: String, CodingKey { case id, number, html, slug, author, detail, createdAt, annotations, annotationRuns }

    public init(id: UUID = UUID(), number: Int, html: String, slug: String, author: Author, detail: String,
                createdAt: Date, annotations: DocumentAnnotations = DocumentAnnotations(), annotationRuns: [AnnotationRun] = []) {
        self.id = id; self.number = number; self.html = html; self.slug = slug
        self.author = author; self.detail = detail; self.createdAt = createdAt
        self.annotations = annotations; self.annotationRuns = annotationRuns
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        number = try c.decode(Int.self, forKey: .number)
        html = try c.decode(String.self, forKey: .html)
        slug = try c.decode(String.self, forKey: .slug)
        author = try c.decode(Author.self, forKey: .author)
        detail = try c.decode(String.self, forKey: .detail)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        annotations = try c.decodeIfPresent(DocumentAnnotations.self, forKey: .annotations) ?? DocumentAnnotations()
        annotationRuns = try c.decodeIfPresent([AnnotationRun].self, forKey: .annotationRuns) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(number, forKey: .number)
        try c.encode(html, forKey: .html)
        try c.encode(slug, forKey: .slug)
        try c.encode(author, forKey: .author)
        try c.encode(detail, forKey: .detail)
        try c.encode(createdAt, forKey: .createdAt)
        if !annotations.fields.isEmpty { try c.encode(annotations, forKey: .annotations) }
        if !annotationRuns.isEmpty { try c.encode(annotationRuns, forKey: .annotationRuns) }
    }
}
