import Foundation

/// Lossless JSON used by the editor's versioned range engine. Keeping unknown fields is
/// deliberate: a newer editor may add anchor diagnostics or tracked-change information.
public enum AnnotationValue: Codable, Equatable, Sendable {
    case object([String: AnnotationValue]), array([AnnotationValue]), string(String), number(Double), bool(Bool), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode([AnnotationValue].self) { self = .array(x) }
        else { self = .object(try c.decode([String: AnnotationValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let x): try c.encode(x)
        case .array(let x): try c.encode(x)
        case .string(let x): try c.encode(x)
        case .number(let x): try c.encode(x)
        case .bool(let x): try c.encode(x)
        case .null: try c.encodeNil()
        }
    }
}

/// Range provenance and local comment threads, serialized alongside the exact HTML
/// revision they describe. Coordinates and transformations belong to the editor.
public struct DocumentAnnotations: Codable, Equatable, Sendable {
    public var fields: [String: AnnotationValue]
    public init(fields: [String: AnnotationValue] = [:]) { self.fields = fields }
    public var revision: Int {
        guard case .number(let n) = fields["revision"] else { return 0 }
        return Int(n)
    }
    public init(from decoder: Decoder) throws {
        fields = try decoder.singleValueContainer().decode([String: AnnotationValue].self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(fields)
    }

    /// Returns a copy without the duplicated `"runs"` array (runs live on `MarginsDocument.annotationRuns`).
    public func strippingRuns() -> DocumentAnnotations {
        guard fields["runs"] != nil else { return self }
        var copy = fields
        copy.removeValue(forKey: "runs")
        return DocumentAnnotations(fields: copy)
    }

    /// Strips duplicated `"runs"` and coalesces adjacent/overlapping identical-origin provenance spans.
    public func compacted() -> DocumentAnnotations {
        var copy = fields
        copy.removeValue(forKey: "runs")
        if case .array(let spans) = copy["spans"], spans.count > 1 {
            copy["spans"] = .array(Self.coalesceSpans(spans))
        }
        return DocumentAnnotations(fields: copy)
    }

    private struct ParsedSpan {
        let groupKey: String
        let start: Double
        let end: Double
        let origin: String
        let runId: String
        let parentRunId: String
        var raw: [String: AnnotationValue]
    }

    private static func parseSpan(_ value: AnnotationValue) -> ParsedSpan? {
        guard case .object(let obj) = value,
              case .string(let blockId) = obj["blockId"],
              case .number(let start) = obj["start"],
              case .number(let end) = obj["end"],
              case .string(let origin) = obj["origin"] else { return nil }
        let side: String
        if case .string(let s) = obj["side"] { side = s } else { side = "" }
        let runId: String
        if case .string(let r) = obj["runId"] { runId = r } else { runId = "" }
        let parentRunId: String
        if case .string(let p) = obj["parentRunId"] { parentRunId = p } else { parentRunId = "" }
        return ParsedSpan(
            groupKey: "\(blockId):\(side)",
            start: start,
            end: end,
            origin: origin,
            runId: runId,
            parentRunId: parentRunId,
            raw: obj
        )
    }

    private static func coalesceSpans(_ spans: [AnnotationValue]) -> [AnnotationValue] {
        var groupOrder: [String] = []
        var groups: [String: [ParsedSpan]] = [:]
        var passthrough: [AnnotationValue] = []

        for value in spans {
            guard let parsed = parseSpan(value) else {
                passthrough.append(value)
                continue
            }
            if groups[parsed.groupKey] == nil { groupOrder.append(parsed.groupKey) }
            groups[parsed.groupKey, default: []].append(parsed)
        }

        var result: [AnnotationValue] = []
        result.reserveCapacity(spans.count)
        for key in groupOrder {
            let sorted = (groups[key] ?? []).sorted { a, b in
                a.start != b.start ? a.start < b.start : a.end < b.end
            }
            var merged: [ParsedSpan] = []
            for span in sorted {
                if var last = merged.last,
                   span.start <= last.end,
                   last.origin == span.origin,
                   last.runId == span.runId,
                   last.parentRunId == span.parentRunId {
                    if span.end > last.end {
                        last.raw["end"] = .number(span.end)
                        merged[merged.count - 1] = ParsedSpan(
                            groupKey: last.groupKey, start: last.start, end: span.end,
                            origin: last.origin, runId: last.runId, parentRunId: last.parentRunId,
                            raw: last.raw
                        )
                    }
                } else {
                    merged.append(span)
                }
            }
            result.append(contentsOf: merged.map { .object($0.raw) })
        }
        result.append(contentsOf: passthrough)
        return result
    }
}

/// A stable invocation identity, separate from a step number and from provider names.
/// Each refinement is a distinct run linked to the original instruction and prior run.
public struct AnnotationRun: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var intentId: UUID
    public var step: Int
    public var provider: String
    public var model: String
    public var createdAt: Date
    public var instruction: String
    public var refinement: String?
    public var parentRunId: UUID?
    public var summary: String
    public var notes: [String]
    public var steps: [AgentStep]
    public var status: String
    public var refinements: [Intent.Refinement]
    public var files: [String]

    enum CodingKeys: String, CodingKey {
        case id, intentId, step, provider, model, createdAt, instruction, refinement, parentRunId, summary, notes, steps, status, refinements, files
    }

    public init(id: UUID = UUID(), intentId: UUID, step: Int, provider: String, model: String,
                createdAt: Date = Date(), instruction: String, refinement: String? = nil,
                parentRunId: UUID? = nil, summary: String = "", notes: [String] = [],
                steps: [AgentStep] = [], status: String = "working", refinements: [Intent.Refinement] = [], files: [String] = []) {
        self.id = id; self.intentId = intentId; self.step = step
        self.provider = provider; self.model = model; self.createdAt = createdAt
        self.instruction = instruction; self.refinement = refinement; self.parentRunId = parentRunId
        self.summary = summary; self.notes = notes; self.steps = steps; self.status = status
        self.refinements = refinements; self.files = files
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        intentId = try c.decode(UUID.self, forKey: .intentId)
        step = try c.decodeIfPresent(Int.self, forKey: .step) ?? 0
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        instruction = try c.decodeIfPresent(String.self, forKey: .instruction) ?? ""
        refinement = try c.decodeIfPresent(String.self, forKey: .refinement)
        parentRunId = try c.decodeIfPresent(UUID.self, forKey: .parentRunId)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        notes = try c.decodeIfPresent([String].self, forKey: .notes) ?? []
        steps = try c.decodeIfPresent([AgentStep].self, forKey: .steps) ?? []
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "done"
        refinements = try c.decodeIfPresent([Intent.Refinement].self, forKey: .refinements) ?? []
        files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
    }
}
