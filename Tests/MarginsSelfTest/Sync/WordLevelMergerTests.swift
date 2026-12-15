import Foundation
@testable import MarginsCore

private func chars(_ s: String) -> [String] { s.map(String.init) }

private func pairsEqual(_ lhs: [(Int, Int)]?, _ rhs: [(Int, Int)]) -> Bool {
    guard let lhs, lhs.count == rhs.count else { return false }
    return zip(lhs, rhs).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
}

func runWordLevelMergerTests() {
    test("WordLevelMerger.lcsPairs trims shared ends and bounds work") {
        check(pairsEqual(WordLevelMerger.lcsPairs(chars("abc"), chars("abc")), [(0, 0), (1, 1), (2, 2)]), "identical sequences")
        check(pairsEqual(WordLevelMerger.lcsPairs(chars("axc"), chars("ayc")), [(0, 0), (2, 2)]), "prefix and suffix kept")
        check(pairsEqual(WordLevelMerger.lcsPairs(chars("abcd"), chars("acbd")), [(0, 0), (2, 1), (3, 3)]), "middle LCS breaks ties toward later base tokens")
        check(pairsEqual(WordLevelMerger.lcsPairs([String](), chars("ab")), []), "empty side")
        check(pairsEqual(WordLevelMerger.lcsPairs(chars("aa"), chars("aaa")), [(0, 0), (1, 1)]), "repeated tokens don't overlap")
        check(WordLevelMerger.lcsPairs(chars("abcdef"), chars("uvwxyz"), maxCells: 10) == nil, "work bound returns nil")
        check(WordLevelMerger.lcsPairs(chars("xabcdefx"), chars("xuvwxyzx"), maxCells: 49) != nil,
              "trimmed ends don't count toward the bound")

        let a = (0..<60).map { _ in ["p", "q", "r"].randomElement()! }
        let b = (0..<60).map { _ in ["p", "q", "r"].randomElement()! }
        if let pairs = WordLevelMerger.lcsPairs(a, b) {
            let strictlyIncreasing = zip(pairs, pairs.dropFirst()).allSatisfy { $0.0 < $1.0 && $0.1 < $1.1 }
            check(strictlyIncreasing && pairs.allSatisfy { a[$0.0] == b[$0.1] }, "random pairs are matching and monotonic")
        } else { check(false, "random sequences are within the bound") }
    }

    test("WordLevelMerger.diffEdits and applyEdits reconstruct the target") {
        let base = chars("kitten"), target = chars("sitting")
        let edits = WordLevelMerger.diffEdits(base: base, target: target) ?? []
        check(!edits.isEmpty, "edits produced")
        check(WordLevelMerger.applyEdits(edits[...], to: base, in: 0..<base.count) == target, "applying edits yields the target")
        check(WordLevelMerger.diffEdits(base: base, target: base)?.isEmpty == true, "no edits for identical input")
        let append = WordLevelMerger.diffEdits(base: chars("ab"), target: chars("abc"))
        check(append == [WordLevelMerger.EditRegion(baseRange: 2..<2, replacement: ["c"])], "append is an empty-range insertion")
        let removeAll = WordLevelMerger.diffEdits(base: chars("ab"), target: [])
        check(removeAll == [WordLevelMerger.EditRegion(baseRange: 0..<2, replacement: [])], "deleting everything")
        let partial = WordLevelMerger.applyEdits([WordLevelMerger.EditRegion(baseRange: 2..<3, replacement: ["X"])][...],
                                                 to: chars("abcde"), in: 1..<4)
        check(partial == ["b", "X", "d"], "applyEdits limited to a range copies untouched tokens around the edit")
    }

    test("WordLevelMerger.rangesOverlap and expandOverlappingCluster") {
        check(WordLevelMerger.rangesOverlap(1..<3, 2..<4) && !WordLevelMerger.rangesOverlap(1..<2, 2..<3), "half-open ranges")
        check(WordLevelMerger.rangesOverlap(2..<2, 2..<2), "two insertions at the same point overlap")
        check(!WordLevelMerger.rangesOverlap(2..<2, 3..<3), "insertions at different points don't")
        check(WordLevelMerger.rangesOverlap(2..<2, 1..<4) && WordLevelMerger.rangesOverlap(1..<4, 2..<2), "insertion inside a replacement")
        check(!WordLevelMerger.rangesOverlap(1..<1, 1..<3) && !WordLevelMerger.rangesOverlap(1..<3, 3..<3),
              "insertion at a replacement boundary does not overlap")

        typealias Edit = WordLevelMerger.EditRegion<String>
        let local = [Edit(baseRange: 0..<2, replacement: []), Edit(baseRange: 3..<5, replacement: []), Edit(baseRange: 9..<10, replacement: [])]
        let remote = [Edit(baseRange: 1..<4, replacement: []), Edit(baseRange: 4..<7, replacement: [])]
        var lEnd = 1, rEnd = 1, end = 4
        WordLevelMerger.expandOverlappingCluster(localEdits: local, remoteEdits: remote, lEnd: &lEnd, rEnd: &rEnd, clusterEnd: &end)
        check(lEnd == 2 && rEnd == 2 && end == 7, "cluster grows transitively and stops before unrelated edits")
    }

    test("WordLevelMerger.mergeTokens three-way outcomes") {
        let base = ["a", " ", "b", " ", "c"]
        check(WordLevelMerger.mergeTokens(base, local: ["A", " ", "b", " ", "c"], remote: ["a", " ", "b", " ", "C"])
              == ["A", " ", "b", " ", "C"], "disjoint edits merge")
        check(WordLevelMerger.mergeTokens(base, local: ["X", " ", "b", " ", "c"], remote: ["Y", " ", "b", " ", "c"]) == nil,
              "conflicting edits return nil")
        check(WordLevelMerger.mergeTokens(base, local: ["Z", " ", "b", " ", "c"], remote: ["Z", " ", "b", " ", "c"])
              == ["Z", " ", "b", " ", "c"], "identical edits merge")
        check(WordLevelMerger.mergeTokens(["a", "b"], local: ["a", "x", "b"], remote: ["a", "y", "b"]) == nil,
              "different insertions at one point conflict")
        check(WordLevelMerger.mergeTokens(["a", "b"], local: ["x", "a", "b"], remote: ["a", "b", "y"]) == ["x", "a", "b", "y"],
              "insertions at different points merge")
        check(WordLevelMerger.mergeTokens(base, local: base, remote: base) == base, "no edits")
    }

    test("WordLevelMerger.tokenizeInlineHTML is lossless") {
        let html = "Hi <a href=\"x>y\">there</a>,\n  café_2 &amp; <br/>end"
        let tokens = WordLevelMerger.tokenizeInlineHTML(html)
        check(tokens.joined() == html, "joining tokens reproduces the input")
        check(tokens.contains("<a href=\"x>y\">") && tokens.contains("</a>") && tokens.contains("<br/>"), "tags are single tokens")
        check(tokens.contains("café_2") && tokens.contains(",\n  ") == false && tokens.contains("\n  "), "words and whitespace runs")
        check(tokens.contains("&") && tokens.contains(";"), "punctuation is one character per token")
        check(WordLevelMerger.tokenizeInlineHTML("<unterminated").joined() == "<unterminated", "an unterminated tag is kept")
        check(WordLevelMerger.tokenizeInlineHTML("").isEmpty, "empty input")
    }

    test("WordLevelMerger.mergeProseBlock respects tags and inline balance") {
        check(WordLevelMerger.mergeProseBlock(base: "<p>a b c</p>", local: "<p>A b c</p>", remote: "<p>a b C</p>") == "<p>A b C</p>",
              "paragraph words merge")
        check(WordLevelMerger.mergeProseBlock(base: "<li>one two</li>", local: "<li>1 two</li>", remote: "<li>one 2</li>") == "<li>1 2</li>",
              "list items are prose")
        check(WordLevelMerger.mergeProseBlock(base: "<p class=\"a\">x y</p>", local: "<p class=\"a\">X y</p>",
                                              remote: "<p class=\"b\">x Y</p>") == nil, "different opening tags refuse")
        check(WordLevelMerger.mergeProseBlock(base: "<div>x y</div>", local: "<div>X y</div>", remote: "<div>x Y</div>") == nil,
              "non-prose tags refuse")
        check(WordLevelMerger.mergeProseBlock(base: "<p>a b c d</p>", local: "<p><em>a b</em> c d</p>",
                                              remote: "<p>a b <strong>c d</strong></p>") == "<p><em>a b</em> <strong>c d</strong></p>",
              "balanced inline markup from both sides")
        check(WordLevelMerger.mergeTokens(WordLevelMerger.tokenizeInlineHTML("x y z"),
                                         local: WordLevelMerger.tokenizeInlineHTML("<b>x y</b> z"),
                                         remote: WordLevelMerger.tokenizeInlineHTML("x <i>y z</i>"))?.joined() == "<b>x <i>y</b> z</i>",
              "crossing inline edits merge at the token level")
        check(WordLevelMerger.mergeProseBlock(base: "<p>x y z</p>", local: "<p><b>x y</b> z</p>", remote: "<p>x <i>y z</i></p>") == nil,
              "a merge that would interleave inline tags is refused")
        check(WordLevelMerger.mergeProseBlock(base: "<p>a</p>", local: "<p>a</p>trailing", remote: "<p>a</p>") == nil,
              "content after the closing tag is not a prose block")
    }

    test("WordLevelMerger.wordDiff spans and unwrapElement") {
        let spans = WordLevelMerger.wordDiff(localHTML: "<p>The <b>quick</b> fox</p>", remoteHTML: "<p>The slow fox &amp; dog</p>")
        check(spans.first == DiffSpan(kind: .unchanged, text: "The "), "unchanged prefix merged into one span")
        check(spans.contains(DiffSpan(kind: .removed, text: "quick")) && spans.contains(DiffSpan(kind: .added, text: "slow")),
              "changed word removed and added")
        check(spans.last == DiffSpan(kind: .added, text: " & dog"), "entities decoded in trailing addition")
        check(zip(spans, spans.dropFirst()).allSatisfy { $0.kind != $1.kind }, "adjacent spans never share a kind")
        check(WordLevelMerger.wordDiff(localHTML: nil, remoteHTML: "<p>New</p>") == [DiffSpan(kind: .added, text: "New")], "nil local")
        check(WordLevelMerger.wordDiff(localHTML: "<p>Old</p>", remoteHTML: nil) == [DiffSpan(kind: .removed, text: "Old")], "nil remote")
        check(WordLevelMerger.wordDiff(localHTML: nil, remoteHTML: nil).isEmpty, "both nil")

        let unwrapped = WordLevelMerger.unwrapElement("  <H2 id=\"x\">Title</h2> ", allowedTags: ["h2"])
        check(unwrapped?.tag == "h2" && unwrapped?.openTag == "<H2 id=\"x\">" && unwrapped?.inner == "Title", "case-insensitive unwrap")
        check(WordLevelMerger.unwrapElement("<p></p>", allowedTags: ["p"])?.inner == "", "empty element")
        check(WordLevelMerger.unwrapElement("<p>x</div>", allowedTags: ["p"]) == nil, "mismatched close tag")
        check(WordLevelMerger.unwrapElement("text", allowedTags: ["p"]) == nil, "not an element")
        check(WordLevelMerger.findTagEnd(Array("<a title='>'>"), from: 0) == 12, "quoted > skipped")
        check(WordLevelMerger.findTagEnd(Array("x<a>"), from: 0) == nil, "start must be <")
    }
}
