import Foundation
@testable import MarginsCore

func runHTMLBlockMergerTests() {
    test("HTMLBlockMerger.splitBlocks handles nesting, void tags, comments and text") {
        check(HTMLBlockMerger.splitBlocks("") == [], "empty input")
        check(HTMLBlockMerger.splitBlocks("<h1>A</h1>\n  <p>B <em>c</em></p>") == ["<h1>A</h1>", "<p>B <em>c</em></p>"],
              "top-level blocks, whitespace between them dropped")
        check(HTMLBlockMerger.splitBlocks("<ul><li><ul><li>x</li></ul></li></ul><p>y</p>")
              == ["<ul><li><ul><li>x</li></ul></li></ul>", "<p>y</p>"], "same-name nesting tracked by depth")
        check(HTMLBlockMerger.splitBlocks("<hr><img src=\"a.png\"><br/><p>z</p>") == ["<hr>", "<img src=\"a.png\">", "<br/>", "<p>z</p>"],
              "void and self-closing tags are their own blocks")
        check(HTMLBlockMerger.splitBlocks("<!-- note --><p>a</p><!-- unterminated") == ["<p>a</p>"],
              "comments between blocks are skipped; an unterminated comment ends parsing")
        check(HTMLBlockMerger.splitBlocks("<p>a<!-- </p> --></p><p>b</p>") == ["<p>a<!-- </p> --></p>", "<p>b</p>"],
              "comments inside a block don't close it")
        check(HTMLBlockMerger.splitBlocks("loose text <p>p</p> tail") == ["loose text", "<p>p</p>", "tail"], "bare text becomes blocks")
        check(HTMLBlockMerger.splitBlocks("<P>Upper</p>") == ["<P>Upper</p>"], "tag names compare case-insensitively")
        check(HTMLBlockMerger.splitBlocks("<p data-x=\"a>b\">q</p>") == ["<p data-x=\"a>b\">q</p>"], "> inside quoted attributes")
        check(HTMLBlockMerger.splitBlocks("<p>unclosed") == ["<p>unclosed"], "an unclosed block runs to the end")
        check(HTMLBlockMerger.splitBlocks("</p><p>x</p>") == ["</p>", "<p>x</p>"], "a stray closing tag is a block of its own")
        check(HTMLBlockMerger.splitBlocks("a < b") == ["a", "<", "b"],
              "a lone < does not hang the scanner")
    }

    test("HTMLBlockMerger.mergeThreeWay fast paths and disjoint edits") {
        let base = "<p>one</p><p>two</p><p>three</p>"
        check(HTMLBlockMerger.mergeThreeWay(base: base, local: "<p>x</p>", remote: "<p>x</p>").html == "<p>x</p>", "identical sides")
        check(HTMLBlockMerger.mergeThreeWay(base: base, local: base, remote: "<p>r</p>").html == "<p>r</p>", "only remote changed")
        check(HTMLBlockMerger.mergeThreeWay(base: base, local: "<p>l</p>", remote: base).html == "<p>l</p>", "only local changed")

        let local = "<h1>Title</h1><p>one</p><p>two</p><p>three</p>"
        let remote = "<p>one</p><p>two</p><p>three</p><p>four</p>"
        let merged = HTMLBlockMerger.mergeThreeWay(base: base, local: local, remote: remote)
        check(merged.conflicts.isEmpty && merged.html == "<h1>Title</h1><p>one</p><p>two</p><p>three</p><p>four</p>",
              "insertions at both ends merge cleanly")

        let deleted = HTMLBlockMerger.mergeThreeWay(base: base, local: "<p>one</p><p>three</p>",
                                                    remote: "<p>one</p><p>two</p><p>THREE</p>")
        check(deleted.conflicts.isEmpty && deleted.html == "<p>one</p><p>THREE</p>", "a deletion and a separate edit both apply")

        let same = HTMLBlockMerger.mergeThreeWay(base: base, local: "<p>one</p><p>2</p><p>three</p><p>L</p>",
                                                 remote: "<p>one</p><p>2</p><p>three</p>")
        check(same.conflicts.isEmpty && same.html == "<p>one</p><p>2</p><p>three</p><p>L</p>", "the same edit on both sides counts once")
    }

    test("HTMLBlockMerger.mergeThreeWay resolves same-block edits word by word, or reports a hunk") {
        let base = "<p>The quick brown fox jumps.</p><p>Tail.</p>"
        let words = HTMLBlockMerger.mergeThreeWay(base: base, local: "<p>The slow brown fox jumps.</p><p>Tail.</p>",
                                                  remote: "<p>The quick brown fox leaps.</p><p>Tail.</p>")
        check(words.conflicts.isEmpty && words.html == "<p>The slow brown fox leaps.</p><p>Tail.</p>", "disjoint word edits merge")

        let clash = HTMLBlockMerger.mergeThreeWay(base: base, local: "<p>The slow brown fox jumps.</p><p>Tail.</p>",
                                                  remote: "<p>The fast brown fox jumps.</p><p>Tail.</p>")
        check(clash.conflicts.count == 1, "overlapping word edits conflict")
        let hunk = clash.conflicts.first
        check(hunk?.blockIndex == 0 && hunk?.localBlockCount == 1, "hunk points at the block")
        check(hunk?.baseHTML == "<p>The quick brown fox jumps.</p>" && hunk?.remoteHTML == "<p>The fast brown fox jumps.</p>",
              "hunk carries base and remote")
        check(clash.html == "<p>The slow brown fox jumps.</p><p>Tail.</p>", "merged HTML keeps the local side")
        check(hunk?.wordDiffMetadata.contains(DiffSpan(kind: .removed, text: "slow")) == true
              && hunk?.wordDiffMetadata.contains(DiffSpan(kind: .added, text: "fast")) == true, "word diff precomputed")

        let tagChange = HTMLBlockMerger.mergeThreeWay(base: "<p>Same text</p>", local: "<h2>Same text</h2>", remote: "<p>Same words</p>")
        check(tagChange.conflicts.count == 1, "different outer tags can't merge word by word")

        let listBase = "<ul><li>a</li><li>b</li><li>c</li></ul>"
        let list = HTMLBlockMerger.mergeThreeWay(base: listBase, local: "<ul><li>A</li><li>b</li><li>c</li></ul>",
                                                 remote: "<ul><li>a</li><li>b</li><li>c</li><li>d</li></ul>")
        check(list.conflicts.isEmpty && list.html == "<ul><li>A</li><li>b</li><li>c</li><li>d</li></ul>", "list items merge inside one list")
        let ordered = HTMLBlockMerger.mergeThreeWay(base: "<ol><li>a</li></ol>", local: "<ol><li>b</li></ol>", remote: "<ul><li>a</li><li>c</li></ul>")
        check(ordered.conflicts.count == 1, "list type changes conflict")
    }

    test("HTMLBlockMerger.mergeThreeWay multi-block overlaps and deletions") {
        let base = "<p>a</p><p>b</p><p>c</p>"
        let parallel = HTMLBlockMerger.mergeThreeWay(base: base, local: "<p>A</p><p>B</p><p>c</p>", remote: "<p>a</p><p>B</p><p>C</p>")
        check(parallel.conflicts.isEmpty && parallel.html == "<p>A</p><p>B</p><p>C</p>", "aligned multi-block edits resolve per block")

        let shape = HTMLBlockMerger.mergeThreeWay(base: base, local: "<p>a</p><p>x</p><p>y</p><p>c</p>", remote: "<p>a</p><p>c</p>")
        check(shape.conflicts.count == 1, "edit versus delete of the same block conflicts")
        let hunk = shape.conflicts.first
        check(hunk?.remoteHTML == nil && hunk?.localHTML == "<p>x</p><p>y</p>" && hunk?.localBlockCount == 2,
              "a remote deletion has no remote HTML and counts local blocks")
        check(shape.html == "<p>a</p><p>x</p><p>y</p><p>c</p>", "local side kept in the merged HTML")

        let later = HTMLBlockMerger.mergeThreeWay(base: "<p>1</p><p>2</p><p>3</p><p>4</p>",
                                                  local: "<h1>New</h1><p>1</p><p>2</p><p>3</p><p>four L</p>",
                                                  remote: "<p>1</p><p>2</p><p>3</p><p>four R</p>")
        check(later.conflicts.first?.blockIndex == 4, "hunk index accounts for clean edits earlier in the document")
    }

    test("HTMLBlockMerger.mergeTwoWay keeps shared blocks and marks the rest") {
        check(HTMLBlockMerger.mergeTwoWay(local: "<p>x</p>", remote: "<p>x</p>").conflicts.isEmpty, "identical documents")
        let result = HTMLBlockMerger.mergeTwoWay(local: "<p>same</p><p>mine</p><p>end</p><p>extra</p>",
                                                 remote: "<p>same</p><p>theirs</p><p>end</p>")
        check(result.html == "<p>same</p><p>mine</p><p>end</p><p>extra</p>", "local blocks kept in order")
        check(result.conflicts.count == 2, "one hunk per differing region")
        check(result.conflicts[0].blockIndex == 1 && result.conflicts[0].baseHTML == nil
              && result.conflicts[0].localHTML == "<p>mine</p>" && result.conflicts[0].remoteHTML == "<p>theirs</p>", "middle hunk")
        check(result.conflicts[1].blockIndex == 3 && result.conflicts[1].remoteHTML == nil, "trailing local-only block")
        let remoteOnly = HTMLBlockMerger.mergeTwoWay(local: "<p>a</p>", remote: "<p>a</p><p>b</p>")
        check(remoteOnly.html == "<p>a</p>" && remoteOnly.conflicts.first?.localHTML == nil
              && remoteOnly.conflicts.first?.localBlockCount == 0, "remote-only tail is a hunk with no local blocks")
    }

    test("ConflictHunk derives and decodes localBlockCount") {
        check(ConflictHunk(blockIndex: 0, localHTML: "<p>a</p><p>b</p><hr>").localBlockCount == 3, "derived from local HTML")
        check(ConflictHunk(blockIndex: 0, localHTML: "").localBlockCount == 0, "empty local HTML")
        check(ConflictHunk(blockIndex: 0, localHTML: "<!-- c -->").localBlockCount == 1, "non-empty local HTML is at least one block")
        check(ConflictHunk(blockIndex: 0, localBlockCount: 5, localHTML: "<p>a</p>").localBlockCount == 5, "explicit count wins")
        let legacy = #"{"id":"11111111-1111-1111-1111-111111111111","blockIndex":2,"localHTML":"<p>a</p><p>b</p>"}"#
        let decoded = try JSONDecoder().decode(ConflictHunk.self, from: Data(legacy.utf8))
        check(decoded.localBlockCount == 2 && decoded.wordDiffMetadata.isEmpty, "legacy sidecar hunks derive the count")
    }
}
