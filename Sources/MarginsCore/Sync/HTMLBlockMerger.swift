import Foundation

/// Stage 1 & 2 HTML block splitter and three-way (plus two-way fallback) block merger.
public enum HTMLBlockMerger {
    public struct HTMLMergeResult: Equatable, Sendable {
        public var html: String
        public var conflicts: [ConflictHunk]
    }

    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr",
    ]

    /// Splits a document's HTML string into its sequence of top-level HTML blocks.
    public static func splitBlocks(_ html: String) -> [String] {
        let chars = Array(html)
        var blocks: [String] = []
        var i = 0

        while i < chars.count {
            while i < chars.count && chars[i].isWhitespace { i += 1 }
            guard i < chars.count else { break }

            if startsWith(chars, at: i, prefix: "<!--") {
                if let end = findSubstring(chars, from: i + 4, target: "-->") {
                    i = end + 3
                } else {
                    break
                }
                continue
            }

            if chars[i] == "<" {
                let start = i
                let parsed = parseElement(chars, from: start)
                let fragment = String(chars[start..<parsed]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !fragment.isEmpty { blocks.append(fragment) }
                i = parsed
            } else {
                let start = i
                while i < chars.count && chars[i] != "<" { i += 1 }
                let text = String(chars[start..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { blocks.append(text) }
            }
        }
        return blocks
    }

    /// Performs a two-stage three-way merge of `local` and `remote` HTML against `base`.
    public static func mergeThreeWay(base: String, local: String, remote: String) -> HTMLMergeResult {
        if local == remote {
            return HTMLMergeResult(html: local, conflicts: [])
        }
        if local == base {
            return HTMLMergeResult(html: remote, conflicts: [])
        }
        if remote == base {
            return HTMLMergeResult(html: local, conflicts: [])
        }

        let baseBlocks = splitBlocks(base)
        let localBlocks = splitBlocks(local)
        let remoteBlocks = splitBlocks(remote)

        guard let localEdits = WordLevelMerger.diffEdits(base: baseBlocks, target: localBlocks),
              let remoteEdits = WordLevelMerger.diffEdits(base: baseBlocks, target: remoteBlocks) else {
            return fallbackWholeDocumentConflict(base: base, local: local, remote: remote)
        }

        var mergedBlocks: [String] = []
        var conflicts: [ConflictHunk] = []
        var basePos = 0
        var li = 0
        var ri = 0

        while li < localEdits.count || ri < remoteEdits.count {
            let lNext = li < localEdits.count ? localEdits[li] : nil
            let rNext = ri < remoteEdits.count ? remoteEdits[ri] : nil

            if let l = lNext, let r = rNext {
                if WordLevelMerger.rangesOverlap(l.baseRange, r.baseRange) {
                    let start = min(l.baseRange.lowerBound, r.baseRange.lowerBound)
                    var end = max(l.baseRange.upperBound, r.baseRange.upperBound)
                    var lEnd = li + 1
                    var rEnd = ri + 1
                    WordLevelMerger.expandOverlappingCluster(
                        localEdits: localEdits, remoteEdits: remoteEdits,
                        lEnd: &lEnd, rEnd: &rEnd, clusterEnd: &end
                    )
                    mergedBlocks.append(contentsOf: baseBlocks[basePos..<start])
                    let bSlice = Array(baseBlocks[start..<end])
                    let lSlice = WordLevelMerger.applyEdits(localEdits[li..<lEnd], to: baseBlocks, in: start..<end)
                    let rSlice = WordLevelMerger.applyEdits(remoteEdits[ri..<rEnd], to: baseBlocks, in: start..<end)
                    resolveOverlappingSlices(base: bSlice, local: lSlice, remote: rSlice,
                                             mergedBlocks: &mergedBlocks, conflicts: &conflicts)
                    basePos = end
                    li = lEnd
                    ri = rEnd
                } else if l.baseRange.lowerBound < r.baseRange.lowerBound ||
                            (l.baseRange.lowerBound == r.baseRange.lowerBound && l.baseRange.isEmpty) {
                    mergedBlocks.append(contentsOf: baseBlocks[basePos..<l.baseRange.lowerBound])
                    mergedBlocks.append(contentsOf: l.replacement)
                    basePos = l.baseRange.upperBound
                    li += 1
                } else {
                    mergedBlocks.append(contentsOf: baseBlocks[basePos..<r.baseRange.lowerBound])
                    mergedBlocks.append(contentsOf: r.replacement)
                    basePos = r.baseRange.upperBound
                    ri += 1
                }
            } else if let l = lNext {
                mergedBlocks.append(contentsOf: baseBlocks[basePos..<l.baseRange.lowerBound])
                mergedBlocks.append(contentsOf: l.replacement)
                basePos = l.baseRange.upperBound
                li += 1
            } else if let r = rNext {
                mergedBlocks.append(contentsOf: baseBlocks[basePos..<r.baseRange.lowerBound])
                mergedBlocks.append(contentsOf: r.replacement)
                basePos = r.baseRange.upperBound
                ri += 1
            }
        }

        mergedBlocks.append(contentsOf: baseBlocks[basePos..<baseBlocks.count])
        return HTMLMergeResult(html: mergedBlocks.joined(), conflicts: conflicts)
    }

    /// Last-resort 2-way merge when no common ancestor exists: keeps identical blocks and
    /// marks only differing regions as conflict hunks.
    public static func mergeTwoWay(local: String, remote: String) -> HTMLMergeResult {
        if local == remote {
            return HTMLMergeResult(html: local, conflicts: [])
        }
        let localBlocks = splitBlocks(local)
        let remoteBlocks = splitBlocks(remote)
        guard let pairs = WordLevelMerger.lcsPairs(localBlocks, remoteBlocks) else {
            return fallbackWholeDocumentConflict(base: nil, local: local, remote: remote)
        }

        var mergedBlocks: [String] = []
        var conflicts: [ConflictHunk] = []
        var li = 0
        var ri = 0

        for (lMatch, rMatch) in pairs {
            if li < lMatch || ri < rMatch {
                let lSlice = Array(localBlocks[li..<lMatch])
                let rSlice = Array(remoteBlocks[ri..<rMatch])
                let idx = mergedBlocks.count
                mergedBlocks.append(contentsOf: lSlice)
                let lHTML = lSlice.isEmpty ? nil : lSlice.joined()
                let rHTML = rSlice.isEmpty ? nil : rSlice.joined()
                conflicts.append(ConflictHunk(
                    blockIndex: idx,
                    baseHTML: nil,
                    localHTML: lHTML,
                    remoteHTML: rHTML,
                    wordDiffMetadata: WordLevelMerger.wordDiff(localHTML: lHTML, remoteHTML: rHTML)
                ))
            }
            mergedBlocks.append(localBlocks[lMatch])
            li = lMatch + 1
            ri = rMatch + 1
        }

        if li < localBlocks.count || ri < remoteBlocks.count {
            let lSlice = Array(localBlocks[li...])
            let rSlice = Array(remoteBlocks[ri...])
            let idx = mergedBlocks.count
            mergedBlocks.append(contentsOf: lSlice)
            let lHTML = lSlice.isEmpty ? nil : lSlice.joined()
            let rHTML = rSlice.isEmpty ? nil : rSlice.joined()
            conflicts.append(ConflictHunk(
                blockIndex: idx,
                baseHTML: nil,
                localHTML: lHTML,
                remoteHTML: rHTML,
                wordDiffMetadata: WordLevelMerger.wordDiff(localHTML: lHTML, remoteHTML: rHTML)
            ))
        }

        return HTMLMergeResult(html: mergedBlocks.joined(), conflicts: conflicts)
    }

    // MARK: - Private resolution helpers

    private static func resolveOverlappingSlices(base: [String],
                                                 local: [String],
                                                 remote: [String],
                                                 mergedBlocks: inout [String],
                                                 conflicts: inout [ConflictHunk]) {
        if local == remote {
            mergedBlocks.append(contentsOf: local)
            return
        }
        if base.count > 1 && base.count == local.count && base.count == remote.count {
            for idx in 0..<base.count {
                let b = base[idx]
                let l = local[idx]
                let r = remote[idx]
                if l == r {
                    mergedBlocks.append(l)
                } else if l == b {
                    mergedBlocks.append(r)
                } else if r == b {
                    mergedBlocks.append(l)
                } else {
                    resolveSingleBlockConflict(base: b, local: l, remote: r,
                                               mergedBlocks: &mergedBlocks, conflicts: &conflicts)
                }
            }
            return
        }
        if base.count == 1 && local.count == 1 && remote.count == 1 {
            resolveSingleBlockConflict(base: base[0], local: local[0], remote: remote[0],
                                       mergedBlocks: &mergedBlocks, conflicts: &conflicts)
            return
        }

        let blockIndex = mergedBlocks.count
        mergedBlocks.append(contentsOf: local)
        let baseHTML = base.isEmpty ? nil : base.joined()
        let localHTML = local.isEmpty ? nil : local.joined()
        let remoteHTML = remote.isEmpty ? nil : remote.joined()
        conflicts.append(ConflictHunk(
            blockIndex: blockIndex,
            baseHTML: baseHTML,
            localHTML: localHTML,
            remoteHTML: remoteHTML,
            wordDiffMetadata: WordLevelMerger.wordDiff(localHTML: localHTML, remoteHTML: remoteHTML)
        ))
    }

    private static func resolveSingleBlockConflict(base: String,
                                                   local: String,
                                                   remote: String,
                                                   mergedBlocks: inout [String],
                                                   conflicts: inout [ConflictHunk]) {
        if let proseMerged = WordLevelMerger.mergeProseBlock(base: base, local: local, remote: remote) {
            mergedBlocks.append(proseMerged)
            return
        }
        if let listMerged = mergeListBlock(base: base, local: local, remote: remote) {
            mergedBlocks.append(listMerged)
            return
        }
        let blockIndex = mergedBlocks.count
        mergedBlocks.append(local)
        conflicts.append(ConflictHunk(
            blockIndex: blockIndex,
            baseHTML: base,
            localHTML: local,
            remoteHTML: remote,
            wordDiffMetadata: WordLevelMerger.wordDiff(localHTML: local, remoteHTML: remote)
        ))
    }

    /// Merges two edits to the same `<ul>` or `<ol>` by merging its `<li>` children cleanly.
    private static func mergeListBlock(base: String, local: String, remote: String) -> String? {
        guard let b = unwrapList(base), let l = unwrapList(local), let r = unwrapList(remote),
              b.tag == l.tag && b.tag == r.tag && b.openTag == l.openTag && b.openTag == r.openTag else {
            return nil
        }
        let result = mergeThreeWay(base: b.inner, local: l.inner, remote: r.inner)
        guard result.conflicts.isEmpty else { return nil }
        return "\(b.openTag)\(result.html)</\(b.tag)>"
    }

    private static func unwrapList(_ html: String) -> (tag: String, openTag: String, inner: String)? {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<"), let openEnd = trimmed.firstIndex(of: ">") else { return nil }
        let openTag = String(trimmed[...openEnd])
        let tagBody = trimmed[trimmed.index(after: trimmed.startIndex)..<openEnd]
        let tag = tagBody.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first.map { String($0).lowercased() } ?? ""
        guard tag == "ul" || tag == "ol" else { return nil }
        let close = "</\(tag)>"
        guard trimmed.lowercased().hasSuffix(close) else { return nil }
        let innerStart = trimmed.index(after: openEnd)
        let innerEnd = trimmed.index(trimmed.endIndex, offsetBy: -close.count)
        guard innerStart <= innerEnd else { return nil }
        return (tag, openTag, String(trimmed[innerStart..<innerEnd]))
    }

    private static func fallbackWholeDocumentConflict(base: String?, local: String, remote: String) -> HTMLMergeResult {
        let hunk = ConflictHunk(
            blockIndex: 0,
            baseHTML: base,
            localHTML: local.isEmpty ? nil : local,
            remoteHTML: remote.isEmpty ? nil : remote,
            wordDiffMetadata: WordLevelMerger.wordDiff(localHTML: local, remoteHTML: remote)
        )
        return HTMLMergeResult(html: local, conflicts: [hunk])
    }

    // MARK: - HTML scanner

    private static func parseElement(_ chars: [Character], from start: Int) -> Int {
        guard let (tagName, tagEnd, isSelfClosing, isClosing) = parseTag(chars, from: start) else {
            return start + 1
        }
        if isClosing || isSelfClosing || voidTags.contains(tagName) {
            return tagEnd
        }

        var depth = 1
        var i = tagEnd
        while i < chars.count && depth > 0 {
            if startsWith(chars, at: i, prefix: "<!--") {
                i = (findSubstring(chars, from: i + 4, target: "-->") ?? chars.count - 3) + 3
                continue
            }
            if chars[i] == "<", let (nextName, nextEnd, nextSelf, nextClosing) = parseTag(chars, from: i) {
                if nextName == tagName {
                    if nextClosing { depth -= 1 }
                    else if !nextSelf { depth += 1 }
                }
                i = nextEnd
            } else {
                i += 1
            }
        }
        return i
    }

    private static func parseTag(_ chars: [Character], from start: Int) -> (name: String, end: Int, selfClosing: Bool, closing: Bool)? {
        guard start < chars.count, chars[start] == "<" else { return nil }
        var i = start + 1
        var quote: Character?
        while i < chars.count {
            let ch = chars[i]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == ">" {
                let raw = String(chars[(start + 1)..<i]).trimmingCharacters(in: .whitespacesAndNewlines)
                let closing = raw.hasPrefix("/")
                let selfClosing = raw.hasSuffix("/")
                let stripped = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let name = stripped.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first.map { String($0).lowercased() } ?? ""
                guard !name.isEmpty else { return nil }
                return (name, i + 1, selfClosing, closing)
            }
            i += 1
        }
        return nil
    }

    private static func startsWith(_ chars: [Character], at index: Int, prefix: String) -> Bool {
        let p = Array(prefix)
        guard index + p.count <= chars.count else { return false }
        for offset in 0..<p.count where chars[index + offset] != p[offset] { return false }
        return true
    }

    private static func findSubstring(_ chars: [Character], from start: Int, target: String) -> Int? {
        let t = Array(target)
        guard !t.isEmpty, start + t.count <= chars.count else { return nil }
        for i in start...(chars.count - t.count) {
            var match = true
            for j in 0..<t.count where chars[i + j] != t[j] {
                match = false
                break
            }
            if match { return i }
        }
        return nil
    }
}
