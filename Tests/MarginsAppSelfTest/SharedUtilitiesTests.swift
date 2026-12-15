import Foundation
import MarginsCore
import SwiftUI
@testable import MarginsShared

@MainActor
func runSharedUtilitiesTests() {
    test("AppState.uniqueURL skips existing documents") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-unique-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = AppState.uniqueURL(named: "Notes", in: dir)
        check(first.lastPathComponent == "Notes.margins", "first name is unnumbered")
        try Data().write(to: first)
        check(AppState.uniqueURL(named: "Notes", in: dir).lastPathComponent == "Notes 2.margins", "second gets 2")
        try Data().write(to: dir.appendingPathComponent("Notes 2.margins"))
        try Data().write(to: dir.appendingPathComponent("Notes 3.margins"))
        check(AppState.uniqueURL(named: "Notes", in: dir).lastPathComponent == "Notes 4.margins", "numbers continue past taken ones")
        check(AppState.uniqueURL(named: "Other", in: dir).lastPathComponent == "Other.margins", "names are independent")
    }

    test("AppState.isUntitledURL only matches Untitled documents in the documents folder") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let docs = AppState.documentsFolder
        check(f.state.isUntitledURL(docs.appendingPathComponent("Untitled 3.margins")), "numbered untitled document")
        check(!f.state.isUntitledURL(docs.appendingPathComponent("Plan.margins")), "named document")
        check(!f.state.isUntitledURL(f.directory.appendingPathComponent("Untitled.margins")), "untitled name elsewhere")
        check(f.state.isUntitledURL(docs.appendingPathComponent("sub/../Untitled.margins")), "paths are standardized")
    }

    test("AppState.updateIntent targets the latest instruction for a step") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        var note = Intent(kind: .edit, step: 1, text: "a manual edit")
        note.summary = "untouched"
        s.doc.intents = [instruction(step: 1, text: "first"), instruction(step: 1, text: "second"), note]
        s.updateIntent(1) { $0.summary = "updated" }
        check(s.doc.intents.map(\.summary) == ["", "updated", "untouched"], "last instruction for the step, manual edits skipped")
        s.updateIntent(42) { $0.summary = "never" }
        check(!s.doc.intents.contains { $0.summary == "never" }, "unknown steps are ignored")
    }

    test("UITypography sizes and control sizes scale with zoom") {
        check(UITextStyle.headline.baseSize == 13 && UITextStyle.caption2.baseSize == 10, "base sizes")
        check(UITextStyle.headline.defaultWeight == .semibold && UITextStyle.body.defaultWeight == nil, "default weights")
        check(UITypography.controlSize(for: 1.0) == .small && UITypography.controlSize(for: 1.1) == .regular
              && UITypography.controlSize(for: 1.5) == .large, "regular control sizes")
        check(UITypography.controlSize(for: 1.0, compact: true) == .mini && UITypography.controlSize(for: 1.25, compact: true) == .small
              && UITypography.controlSize(for: 2.0, compact: true) == .regular, "compact control sizes")
        check(UITypography.font(.body, scale: 0.1) == .system(size: 6, weight: .regular, design: .default), "fonts never go below 6pt")
        check(UITypography.font(size: 10, scale: 2, family: FontPreferences.systemSerif) == .system(size: 20, weight: .regular, design: .serif),
              "system serif family")
        check(UITypography.font(size: 10, scale: 1, design: .monospaced, family: "Georgia")
              == .system(size: 10, weight: .regular, design: .monospaced), "monospaced design wins over the family")
        check(UITypography.font(size: 10, scale: 1, family: "  ") == .system(size: 10, weight: .regular, design: .default),
              "blank family is the system font")
        check(UITypography.font(.headline, scale: 1) == .system(size: 13, weight: .semibold, design: .default), "headline is semibold")
    }

    test("Local, ThemeStore and PlatformRuntime basics") {
        let local = Local(3)
        local.value += 1
        check(local.value == 4, "Local stores a mutable value")
        let store = ThemeStore.shared
        check(store.themes.first?.id == MarginsTheme.defaultID, "the default theme leads the catalog")
        check(store.theme(id: "definitely-missing").id == MarginsTheme.defaultID, "unknown theme ids fall back")
        check(ThemeStore.userThemesDirectory.path.hasSuffix("Margins/Themes"), "user themes folder location")
        check(EditorBridge.editorDirectory.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("editor.html").path) } == true,
              "editor resources are found from the SwiftPM build")
        if let bundled = ThemeStore.bundledThemesDirectory {
            check(!ThemeLoader.loadDirectory(bundled) { _ in }.isEmpty, "bundled themes load")
        } else { check(false, "bundled themes directory found") }
        let services = RecordingPlatformServices()
        PlatformRuntime.services = services
        let f = AppStateFixture()
        defer { f.tearDown() }
        check(PlatformRuntime.services !== services, "each fixture installs its own services")
        check(f.state.isDocumentWindowFocused == false, "window focus comes from PlatformServices")
        f.services.focused = true
        check(f.state.isDocumentWindowFocused, "focus changes are read live")
    }
}
