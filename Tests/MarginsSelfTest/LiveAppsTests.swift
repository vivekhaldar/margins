import Foundation
@testable import MarginsCore

func runLiveAppsTests() {
    let app = """
    <figure data-app="map"><svg viewBox="0 0 10 10" onclick="go()"><title>Map</title><rect width="5" height="5"/></svg>\
    <img src="data:image/png;base64,iVBORw0KGgo="><script>(() => { if (1 < 2 && 3 > 2) go('<b>'); })()</script>\
    <figcaption>Clickable map</figcaption></figure>
    """

    test("live apps keep their svg and data uris") {
        var doc = MarginsDocument()
        let svg = #"<svg viewBox="0 0 10 10"><title>Flow</title></svg>"#
        let html = doc.internalizeImages("<figure>\(svg)</figure>\(app)<p>after</p>")
        check(html.contains(app), "app source is untouched")
        check(html.hasPrefix("<figure><img src=\"margins-asset://img/"), "static svg outside the app is still lifted")
        check(doc.assets.count == 1, "only the static svg became an asset")
        check(MarginsDocument.liveAppRanges(in: "<figure><p>x</p></figure>").isEmpty, "plain figures are not apps")
    }

    test("live apps export a static markdown fallback") {
        let md = MarkdownExporter.markdown(fromHTML: "<p>Before</p>\(app)<p>After &lt;ok&gt;</p>")
        check(md.contains("*Interactive app: Clickable map (open this document in Margins to use it).*"), "caption fallback")
        check(!md.contains("go(") && !md.contains("<b>"), "script source never leaks into markdown")
        check(md.hasPrefix("Before") && md.contains("After <ok>"), "surrounding prose survives raw-text scripts")
        let bare = MarkdownExporter.markdown(fromHTML: #"<figure data-app="x"><canvas></canvas></figure>"#)
        check(bare.contains("*Interactive app (open this document in Margins to use it).*"), "fallback without caption")
    }

    test("prompt allows self-contained live apps") {
        let prompt = PromptBuilder.system(tools: nil)
        check(prompt.contains("<figure data-app=\"NAME\">"), "prompt describes the app block")
        check(prompt.contains("document.currentScript.closest('figure')"), "prompt tells apps how to find their container")
        check(prompt.contains("No classes, styles, scripts or ids outside live apps."), "sanitized prose rule kept")
    }
}
