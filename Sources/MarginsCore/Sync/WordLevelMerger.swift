import Foundation

/// Generic LCS and three-way sequence merge primitives plus intra-block word-level HTML merging.
public enum WordLevelMerger {
    public struct EditRegion<T: Equatable>: Equatable {
        public let baseRange: Range<Int>
        public let replacement: [T]
    }

    public struct ThreeWayConflict<T: Equatable>: Equatable {
        public let baseRange: Range<Int>
        public let localSlice: [T]
        public let remoteSlice: [T]
    }

    /// Computes LCS index pairs between `a` and `b` with prefix/suffix trimming.
    /// Returns `nil` if the unmatched middle exceeds `maxCells` to bound worst-case time/memory.
    public static func lcsPairs<T: Equatable>(_ a: [T], _ b: [T], maxCells: Int = 1_000_000) -> [(Int, Int)]? {
        var prefix = 0
        while prefix < a.count && prefix < b.count && a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < a.count - prefix && suffix < b.count - prefix &&
                a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }

        let n = a.count - prefix - suffix
        let m = b.count - prefix - suffix
        guard (n + 1) * (m + 1) <= maxCells else { return nil }

        var pairs: [(Int, Int)] = []
        pairs.reserveCapacity(prefix + suffix + min(n, m))
        for i in 0..<prefix { pairs.append((i, i)) }

        if n > 0 && m > 0 {
            let width = m + 1
            var dp = [Int](repeating: 0, count: (n + 1) * width)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    if a[prefix + i] == b[prefix + j] {
                        dp[i * width + j] = 1 + dp[(i + 1) * width + (j + 1)]
                    } else {
                        dp[i * width + j] = max(dp[(i + 1) * width + j], dp[i * width + (j + 1)])
                    }
                }
            }
            var i = 0
            var j = 0
            while i < n && j < m {
                if a[prefix + i] == b[prefix + j] {
                    pairs.append((prefix + i, prefix + j))
                    i += 1
                    j += 1
                } else if dp[(i + 1) * width + j] >= dp[i * width + (j + 1)] {
                    i += 1
                } else {
                    j += 1
                }
            }
        }

        for k in stride(from: suffix, through: 1, by: -1) {
            pairs.append((a.count - k, b.count - k))
        }
        return pairs
    }

    /// Converts LCS pairs from `base` → `target` into minimal edit regions on `base`.
    public static func diffEdits<T: Equatable>(base: [T], target: [T]) -> [EditRegion<T>]? {
        guard let pairs = lcsPairs(base, target) else { return nil }
        var edits: [EditRegion<T>] = []
        var bIdx = 0
        var tIdx = 0
        for (bi, ti) in pairs {
            if bIdx < bi || tIdx < ti {
                edits.append(EditRegion(baseRange: bIdx..<bi, replacement: Array(target[tIdx..<ti])))
            }
            bIdx = bi + 1
            tIdx = ti + 1
        }
        if bIdx < base.count || tIdx < target.count {
            edits.append(EditRegion(baseRange: bIdx..<base.count, replacement: Array(target[tIdx..<target.count])))
        }
        return edits
    }

    /// Walks two sorted edit lists against `base`, invoking `resolveOverlap` when edits collide.
    /// Returns `nil` if `resolveOverlap` returns `nil` (aborting merge).
    static func mergeEditStreams(
        base: [String],
        localEdits: [EditRegion<String>],
        remoteEdits: [EditRegion<String>],
        resolveOverlap: (_ baseRange: Range<Int>, _ localSlice: [String], _ remoteSlice: [String], _ outputOffset: Int) -> [String]?
    ) -> [String]? {
        var output: [String] = []
        var basePos = 0
        var li = 0
        var ri = 0

        while li < localEdits.count || ri < remoteEdits.count {
            let lNext = li < localEdits.count ? localEdits[li] : nil
            let rNext = ri < remoteEdits.count ? remoteEdits[ri] : nil

            if let l = lNext, let r = rNext {
                if rangesOverlap(l.baseRange, r.baseRange) {
                    var end = max(l.baseRange.upperBound, r.baseRange.upperBound)
                    let start = min(l.baseRange.lowerBound, r.baseRange.lowerBound)
                    var lEnd = li + 1
                    var rEnd = ri + 1
                    expandOverlappingCluster(localEdits: localEdits, remoteEdits: remoteEdits,
                                             lEnd: &lEnd, rEnd: &rEnd, clusterEnd: &end)
                    output.append(contentsOf: base[basePos..<start])
                    let lSlice = applyEdits(localEdits[li..<lEnd], to: base, in: start..<end)
                    let rSlice = applyEdits(remoteEdits[ri..<rEnd], to: base, in: start..<end)
                    guard let resolved = resolveOverlap(start..<end, lSlice, rSlice, output.count) else {
                        return nil
                    }
                    output.append(contentsOf: resolved)
                    basePos = end
                    li = lEnd
                    ri = rEnd
                } else if l.baseRange.lowerBound < r.baseRange.lowerBound ||
                            (l.baseRange.lowerBound == r.baseRange.lowerBound && l.baseRange.isEmpty) {
                    output.append(contentsOf: base[basePos..<l.baseRange.lowerBound])
                    output.append(contentsOf: l.replacement)
                    basePos = l.baseRange.upperBound
                    li += 1
                } else {
                    output.append(contentsOf: base[basePos..<r.baseRange.lowerBound])
                    output.append(contentsOf: r.replacement)
                    basePos = r.baseRange.upperBound
                    ri += 1
                }
            } else if let l = lNext {
                output.append(contentsOf: base[basePos..<l.baseRange.lowerBound])
                output.append(contentsOf: l.replacement)
                basePos = l.baseRange.upperBound
                li += 1
            } else if let r = rNext {
                output.append(contentsOf: base[basePos..<r.baseRange.lowerBound])
                output.append(contentsOf: r.replacement)
                basePos = r.baseRange.upperBound
                ri += 1
            }
        }
        output.append(contentsOf: base[basePos..<base.count])
        return output
    }

    /// Three-way merge of two token sequences against a common base.
    /// Returns the merged sequence if all edits are disjoint or identical, or `nil` if any overlap conflicts.
    public static func mergeTokens(_ base: [String], local: [String], remote: [String]) -> [String]? {
        guard let localEdits = diffEdits(base: base, target: local),
              let remoteEdits = diffEdits(base: base, target: remote) else {
            return nil
        }
        return mergeEditStreams(base: base, localEdits: localEdits, remoteEdits: remoteEdits) { _, lSlice, rSlice, _ in
            lSlice == rSlice ? lSlice : nil
        }
    }

    public static func rangesOverlap(_ a: Range<Int>, _ b: Range<Int>) -> Bool {
        if a.isEmpty && b.isEmpty {
            return a.lowerBound == b.lowerBound
        }
        if a.isEmpty {
            return a.lowerBound > b.lowerBound && a.lowerBound < b.upperBound
        }
        if b.isEmpty {
            return b.lowerBound > a.lowerBound && b.lowerBound < a.upperBound
        }
        return a.lowerBound < b.upperBound && b.lowerBound < a.upperBound
    }

    public static func expandOverlappingCluster<T: Equatable>(
        localEdits: [EditRegion<T>],
        remoteEdits: [EditRegion<T>],
        lEnd: inout Int,
        rEnd: inout Int,
        clusterEnd: inout Int
    ) {
        var expanded = true
        while expanded {
            expanded = false
            while lEnd < localEdits.count && localEdits[lEnd].baseRange.lowerBound < clusterEnd {
                clusterEnd = max(clusterEnd, localEdits[lEnd].baseRange.upperBound)
                lEnd += 1
                expanded = true
            }
            while rEnd < remoteEdits.count && remoteEdits[rEnd].baseRange.lowerBound < clusterEnd {
                clusterEnd = max(clusterEnd, remoteEdits[rEnd].baseRange.upperBound)
                rEnd += 1
                expanded = true
            }
        }
    }

    public static func applyEdits<T: Equatable>(
        _ edits: ArraySlice<EditRegion<T>>,
        to base: [T],
        in range: Range<Int>
    ) -> [T] {
        var out: [T] = []
        var cursor = range.lowerBound
        for edit in edits {
            if cursor < edit.baseRange.lowerBound {
                out.append(contentsOf: base[cursor..<edit.baseRange.lowerBound])
            }
            out.append(contentsOf: edit.replacement)
            cursor = edit.baseRange.upperBound
        }
        if cursor < range.upperBound {
            out.append(contentsOf: base[cursor..<range.upperBound])
        }
        return out
    }

    /// Tokenizes inner HTML into lossless tag, whitespace, word, and punctuation tokens.
    public static func tokenizeInlineHTML(_ html: String) -> [String] {
        var tokens: [String] = []
        let chars = Array(html)
        var i = 0
        while i < chars.count {
            if chars[i] == "<" {
                let start = i
                i = (findTagEnd(chars, from: start) ?? (chars.count - 1)) + 1
                tokens.append(String(chars[start..<i]))
            } else if chars[i].isWhitespace {
                let start = i
                while i < chars.count && chars[i].isWhitespace { i += 1 }
                tokens.append(String(chars[start..<i]))
            } else if chars[i].isLetter || chars[i].isNumber || chars[i] == "_" {
                let start = i
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { i += 1 }
                tokens.append(String(chars[start..<i]))
            } else {
                tokens.append(String(chars[i]))
                i += 1
            }
        }
        return tokens
    }

    /// Attempts an intra-block word-level 3-way merge of prose HTML blocks with matching outer tags.
    public static func mergeProseBlock(base: String, local: String, remote: String) -> String? {
        guard let bParts = unwrapProseBlock(base),
              let lParts = unwrapProseBlock(local),
              let rParts = unwrapProseBlock(remote),
              bParts.tag == lParts.tag && bParts.tag == rParts.tag,
              bParts.openTag == lParts.openTag && bParts.openTag == rParts.openTag else {
            return nil
        }

        let bTokens = tokenizeInlineHTML(bParts.inner)
        let lTokens = tokenizeInlineHTML(lParts.inner)
        let rTokens = tokenizeInlineHTML(rParts.inner)

        guard let merged = mergeTokens(bTokens, local: lTokens, remote: rTokens),
              hasBalancedInlineTags(merged) else {
            return nil
        }
        return "\(bParts.openTag)\(merged.joined())</\(bParts.tag)>"
    }

    /// Computes plain-text word-level diff spans from `localHTML` to `remoteHTML` for conflict UI highlights.
    public static func wordDiff(localHTML: String?, remoteHTML: String?) -> [DiffSpan] {
        let localText = plainText(fromHTML: localHTML ?? "")
        let remoteText = plainText(fromHTML: remoteHTML ?? "")
        let lTokens = tokenizePlainWords(localText)
        let rTokens = tokenizePlainWords(remoteText)

        guard let pairs = lcsPairs(lTokens, rTokens) else {
            var fallback: [DiffSpan] = []
            if !localText.isEmpty { fallback.append(DiffSpan(kind: .removed, text: localText)) }
            if !remoteText.isEmpty { fallback.append(DiffSpan(kind: .added, text: remoteText)) }
            return fallback
        }

        var spans: [DiffSpan] = []
        var li = 0
        var ri = 0
        for (lMatch, rMatch) in pairs {
            if li < lMatch { appendSpan(&spans, kind: .removed, text: lTokens[li..<lMatch].joined()) }
            if ri < rMatch { appendSpan(&spans, kind: .added, text: rTokens[ri..<rMatch].joined()) }
            appendSpan(&spans, kind: .unchanged, text: lTokens[lMatch])
            li = lMatch + 1
            ri = rMatch + 1
        }
        if li < lTokens.count { appendSpan(&spans, kind: .removed, text: lTokens[li...].joined()) }
        if ri < rTokens.count { appendSpan(&spans, kind: .added, text: rTokens[ri...].joined()) }
        return spans
    }

    // MARK: - Private helpers

    private static let proseTags: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "li"]
    private static let voidInlineTags: Set<String> = ["br", "img", "wbr", "input"]

    /// Finds the index of the closing `>` for an HTML tag starting at `start`, respecting quoted attributes.
    static func findTagEnd(_ chars: [Character], from start: Int) -> Int? {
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
                return i
            }
            i += 1
        }
        return nil
    }

    static func unwrapElement(_ html: String, allowedTags: Set<String>) -> (tag: String, openTag: String, inner: String)? {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<"), let openEnd = trimmed.firstIndex(of: ">") else { return nil }
        let openTag = String(trimmed[...openEnd])
        let tagBody = trimmed[trimmed.index(after: trimmed.startIndex)..<openEnd]
        let tagName = tagBody.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first.map { String($0).lowercased() } ?? ""
        guard allowedTags.contains(tagName) else { return nil }
        let closeTag = "</\(tagName)>"
        guard trimmed.lowercased().hasSuffix(closeTag) else { return nil }
        let innerStart = trimmed.index(after: openEnd)
        let innerEnd = trimmed.index(trimmed.endIndex, offsetBy: -closeTag.count)
        guard innerStart <= innerEnd else { return nil }
        return (tagName, openTag, String(trimmed[innerStart..<innerEnd]))
    }

    private static func unwrapProseBlock(_ html: String) -> (tag: String, openTag: String, inner: String)? {
        unwrapElement(html, allowedTags: proseTags)
    }

    private static func hasBalancedInlineTags(_ tokens: [String]) -> Bool {
        var stack: [String] = []
        for token in tokens where token.hasPrefix("<") && token.hasSuffix(">") {
            if token.hasPrefix("<!--") || token.hasSuffix("/>") { continue }
            let inner = token.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            if inner.hasPrefix("/") {
                let name = inner.dropFirst().split(whereSeparator: \.isWhitespace).first.map { String($0).lowercased() } ?? ""
                guard stack.last == name else { return false }
                stack.removeLast()
            } else {
                let name = inner.split(whereSeparator: \.isWhitespace).first.map { String($0).lowercased() } ?? ""
                if !name.isEmpty && !voidInlineTags.contains(name) {
                    stack.append(name)
                }
            }
        }
        return stack.isEmpty
    }

    private static func plainText(fromHTML html: String) -> String {
        let stripped = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return stripped
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func tokenizePlainWords(_ text: String) -> [String] {
        var tokens: [String] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if chars[i].isWhitespace {
                let start = i
                while i < chars.count && chars[i].isWhitespace { i += 1 }
                tokens.append(String(chars[start..<i]))
            } else if chars[i].isLetter || chars[i].isNumber || chars[i] == "_" {
                let start = i
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { i += 1 }
                tokens.append(String(chars[start..<i]))
            } else {
                tokens.append(String(chars[i]))
                i += 1
            }
        }
        return tokens
    }

    private static func appendSpan(_ spans: inout [DiffSpan], kind: DiffSpan.Kind, text: String) {
        guard !text.isEmpty else { return }
        if var last = spans.last, last.kind == kind {
            last.text += text
            spans[spans.count - 1] = last
        } else {
            spans.append(DiffSpan(kind: kind, text: text))
        }
    }
}
