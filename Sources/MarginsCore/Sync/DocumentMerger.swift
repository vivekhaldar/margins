import Foundation

/// Structured field-by-field three-way merger for `MarginsDocument`.
public enum DocumentMerger {
    /// Merges `local` and `remote` against an optional cached `base` snapshot.
    /// Falls back to the newest shared `Version.id` when `base` is `nil`, and to
    /// two-way block alignment if no shared version exists.
    public static func merge(base: MarginsDocument?,
                             local: MarginsDocument,
                             remote: MarginsDocument) -> MergeResult {
        let resolvedBase: MarginsDocument?
        let ancestorSource: AncestorSource
        if let base {
            resolvedBase = base
            ancestorSource = .baseCache
        } else if let shared = newestSharedVersion(local: local, remote: remote) {
            resolvedBase = MarginsDocument(
                html: shared.html,
                intents: [],
                versions: [shared],
                nextStep: 1
            )
            ancestorSource = .sharedVersion
        } else {
            resolvedBase = nil
            ancestorSource = .twoWayFallback
        }

        let htmlMerge: HTMLBlockMerger.HTMLMergeResult
        if let baseDoc = resolvedBase {
            htmlMerge = HTMLBlockMerger.mergeThreeWay(base: baseDoc.html, local: local.html, remote: remote.html)
        } else {
            htmlMerge = HTMLBlockMerger.mergeTwoWay(local: local.html, remote: remote.html)
        }

        var merged = local
        merged.format = max(local.format, remote.format)
        merged.html = htmlMerge.html
        merged.assets = mergeAssets(local: local.assets, remote: remote.assets)
        merged.versions = mergeVersions(local: local.versions, remote: remote.versions)
        merged.intents = mergeIntents(local: local.intents, remote: remote.intents)
        merged.annotationRuns = mergeAnnotationRuns(local: local.annotationRuns, remote: remote.annotationRuns)
        merged.nextStep = max(local.nextStep, remote.nextStep)
        merged.annotations = mergeAnnotations(local: local.annotations, remote: remote.annotations)
        if merged.projectFolder == nil { merged.projectFolder = remote.projectFolder }
        merged.compact()

        return MergeResult(
            mergedDocument: merged,
            conflicts: htmlMerge.conflicts,
            usedAncestor: ancestorSource
        )
    }

    // MARK: - Ancestor discovery

    public static func newestSharedVersion(local: MarginsDocument, remote: MarginsDocument) -> Version? {
        let remoteIDs = Set(remote.versions.map(\.id))
        let shared = local.versions.filter { remoteIDs.contains($0.id) }
        return shared.max { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.number < b.number
        }
    }

    // MARK: - Metadata unions

    private static func mergeAssets(local: [String: Asset], remote: [String: Asset]) -> [String: Asset] {
        var merged = remote
        for (hash, asset) in local {
            merged[hash] = asset
        }
        return merged
    }

    private static func mergeVersions(local: [Version], remote: [Version]) -> [Version] {
        var byID: [UUID: Version] = [:]
        for v in remote { byID[v.id] = v }
        for v in local { byID[v.id] = v }
        var ordered = byID.values.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            if a.number != b.number { return a.number < b.number }
            return a.id.uuidString < b.id.uuidString
        }
        let needsRenumber = ordered.enumerated().contains { idx, v in v.number != idx + 1 }
        if needsRenumber {
            for idx in ordered.indices {
                ordered[idx].number = idx + 1
            }
        }
        return ordered
    }

    private static func mergeIntents(local: [Intent], remote: [Intent]) -> [Intent] {
        var byID: [UUID: Intent] = [:]
        for intent in local { byID[intent.id] = intent }
        for rIntent in remote {
            if let lIntent = byID[rIntent.id] {
                byID[rIntent.id] = mergeSharedIntent(local: lIntent, remote: rIntent)
            } else {
                byID[rIntent.id] = rIntent
            }
        }
        return byID.values.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            if a.step != b.step { return a.step < b.step }
            return a.id.uuidString < b.id.uuidString
        }
    }

    private static func mergeSharedIntent(local: Intent, remote: Intent) -> Intent {
        var merged = local
        merged.status = moreAdvancedStatus(local.status, remote.status)
        merged.refinements = unionRefinements(local.refinements, remote.refinements)
        merged.notes = unionStrings(local.notes, remote.notes)
        if let mergedSteps = unionSteps(local.steps, remote.steps) {
            merged.steps = mergedSteps
        }
        if merged.summary.isEmpty && !remote.summary.isEmpty { merged.summary = remote.summary }
        if (merged.reply ?? "").isEmpty, let rReply = remote.reply, !rReply.isEmpty { merged.reply = rReply }
        if let mergedFiles = unionOptionalStrings(local.files, remote.files) {
            merged.files = mergedFiles
        }
        if merged.cloudTask == nil { merged.cloudTask = remote.cloudTask }
        return merged
    }

    private static func moreAdvancedStatus(_ a: Intent.Status, _ b: Intent.Status) -> Intent.Status {
        func rank(_ s: Intent.Status) -> Int {
            switch s {
            case .working: return 1
            case .failed: return 2
            case .pending: return 3
            case .reviewed: return 4
            case .done: return 5
            }
        }
        return rank(b) > rank(a) ? b : a
    }

    private static func mergeAnnotationRuns(local: [AnnotationRun], remote: [AnnotationRun]) -> [AnnotationRun] {
        var byID: [UUID: AnnotationRun] = [:]
        for run in local { byID[run.id] = run }
        for rRun in remote {
            if var lRun = byID[rRun.id] {
                lRun.refinements = unionRefinements(lRun.refinements, rRun.refinements)
                lRun.notes = unionStrings(lRun.notes, rRun.notes)
                lRun.steps = unionSteps(lRun.steps, rRun.steps) ?? lRun.steps
                lRun.files = unionStrings(lRun.files, rRun.files)
                if lRun.summary.isEmpty && !rRun.summary.isEmpty { lRun.summary = rRun.summary }
                lRun.status = moreAdvancedRunStatus(lRun.status, rRun.status)
                byID[rRun.id] = lRun
            } else {
                byID[rRun.id] = rRun
            }
        }
        return byID.values.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.id.uuidString < b.id.uuidString
        }
    }

    private static func moreAdvancedRunStatus(_ a: String, _ b: String) -> String {
        let order = ["working": 1, "failed": 2, "pending": 3, "reviewed": 4, "done": 5]
        return (order[b] ?? 0) > (order[a] ?? 0) ? b : a
    }

    private static func mergeAnnotations(local: DocumentAnnotations, remote: DocumentAnnotations) -> DocumentAnnotations {
        if local == remote { return local }
        if local.fields.isEmpty { return remote }
        if remote.fields.isEmpty { return local }

        var fields = local.fields
        for (key, value) in remote.fields where fields[key] == nil {
            fields[key] = value
        }

        // Union comment threads by ID; the editor re-aligns offsets via quote/anchor alignment on load.
        let localComments = extractArray(local.fields["comments"])
        let remoteComments = extractArray(remote.fields["comments"])
        if !localComments.isEmpty || !remoteComments.isEmpty {
            fields["comments"] = .array(unionAnnotationObjects(localComments, remoteComments))
        }

        // Union provenance spans by ID if present.
        let localSpans = extractArray(local.fields["spans"])
        let remoteSpans = extractArray(remote.fields["spans"])
        if !localSpans.isEmpty || !remoteSpans.isEmpty {
            fields["spans"] = .array(unionAnnotationObjects(localSpans, remoteSpans))
        }

        let maxRev = max(local.revision, remote.revision)
        if maxRev > 0 {
            fields["revision"] = .number(Double(maxRev))
        }
        return DocumentAnnotations(fields: fields).compacted()
    }

    private static func extractArray(_ value: AnnotationValue?) -> [AnnotationValue] {
        guard case .array(let items) = value else { return [] }
        return items
    }

    private static func unionAnnotationObjects(_ local: [AnnotationValue], _ remote: [AnnotationValue]) -> [AnnotationValue] {
        var result: [AnnotationValue] = []
        var seenIDs = Set<String>()
        var indexByID: [String: Int] = [:]

        for item in local {
            if let id = objectID(item) {
                if seenIDs.insert(id).inserted {
                    indexByID[id] = result.count
                    result.append(item)
                }
            } else {
                result.append(item)
            }
        }
        for item in remote {
            if let id = objectID(item) {
                if let idx = indexByID[id] {
                    result[idx] = mergeAnnotationComment(local: result[idx], remote: item)
                } else if seenIDs.insert(id).inserted {
                    indexByID[id] = result.count
                    result.append(item)
                }
            } else if !result.contains(item) {
                result.append(item)
            }
        }
        return result
    }

    private static func objectID(_ value: AnnotationValue) -> String? {
        guard case .object(let dict) = value, case .string(let id) = dict["id"] else { return nil }
        return id
    }

    private static func mergeAnnotationComment(local: AnnotationValue, remote: AnnotationValue) -> AnnotationValue {
        guard case .object(var lDict) = local, case .object(let rDict) = remote else { return local }
        // If one side resolved the thread, keep the resolved state.
        if case .bool(true) = rDict["resolved"] {
            lDict["resolved"] = .bool(true)
        }
        // Union replies if both sides carry a replies array.
        if case .array(let lReplies) = lDict["replies"], case .array(let rReplies) = rDict["replies"] {
            var merged = lReplies
            for reply in rReplies where !merged.contains(reply) {
                merged.append(reply)
            }
            lDict["replies"] = .array(merged)
        } else if lDict["replies"] == nil, let rReplies = rDict["replies"] {
            lDict["replies"] = rReplies
        }
        return .object(lDict)
    }

    private static func unionRefinements(_ a: [Intent.Refinement], _ b: [Intent.Refinement]) -> [Intent.Refinement] {
        var out = a
        for item in b where !out.contains(item) {
            out.append(item)
        }
        return out.sorted { $0.at < $1.at }
    }

    private static func unionStrings(_ a: [String], _ b: [String]) -> [String] {
        var out = a
        for s in b where !out.contains(s) {
            out.append(s)
        }
        return out
    }

    private static func unionOptionalStrings(_ a: [String]?, _ b: [String]?) -> [String]? {
        if a == nil && b == nil { return nil }
        return unionStrings(a ?? [], b ?? [])
    }

    private static func unionSteps(_ a: [AgentStep]?, _ b: [AgentStep]?) -> [AgentStep]? {
        if a == nil && b == nil { return nil }
        var byID: [String: AgentStep] = [:]
        var orderedIDs: [String] = []
        for step in (a ?? []) + (b ?? []) {
            if byID[step.id] == nil {
                orderedIDs.append(step.id)
                byID[step.id] = step
            } else if step.status == .done || step.status == .failed {
                byID[step.id] = step
            }
        }
        return orderedIDs.compactMap { byID[$0] }
    }
}
