import MarginsCore
import MarginsShared
import SwiftUI

/// Hardware-keyboard and iPad menu-bar commands matching the Mac menus.
struct IPadCommands: Commands {
    @FocusedObject private var state: AppState?

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Document") { NotificationCenter.default.post(name: .ipadNewDocument, object: nil) }
                .keyboardShortcut("n")
            Button("New Window") { NotificationCenter.default.post(name: .ipadNewWindow, object: nil) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Open…") { NotificationCenter.default.post(name: .ipadImportDocument, object: nil) }
                .keyboardShortcut("o")
        }
        CommandGroup(after: .saveItem) {
            Button("Export HTML…") { NotificationCenter.default.post(name: .ipadExportHTML, object: nil) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(state == nil)
            Button("Share Markdown…") { NotificationCenter.default.post(name: .ipadShareMarkdown, object: nil) }
                .disabled(state == nil)
            Button("Move to Margins Library") {
                if let state { SyncController.shared.moveToSyncedLibrary(state: state) }
            }
            .disabled(state == nil || SyncController.shared.isInSyncedLibrary(state?.fileURL ?? URL(fileURLWithPath: "/")))
        }
        CommandGroup(after: .textEditing) {
            Button("Find in Document…") { Task { await state?.editor.showFind() } }
                .keyboardShortcut("f")
            Button("Find Next") { Task { await state?.editor.findNext() } }
                .keyboardShortcut("g")
            Button("Find Previous") { Task { await state?.editor.findNext(backward: true) } }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandMenu("Format") { formatItems }
        CommandMenu("Insert") {
            Button("Link…") { state?.editLink() }.keyboardShortcut("k")
                .disabled((state?.semanticZoomStop.rawValue ?? 100) < 100)
            Button("Image…") { NotificationCenter.default.post(name: .ipadInsertPhoto, object: nil) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled((state?.semanticZoomStop.rawValue ?? 100) < 100)
        }
        CommandGroup(before: .toolbar) { viewItems }
        CommandMenu("Review") {
            Button("Accept All Changes") { state?.reviewAll(accept: true) }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled((state?.semanticZoomStop.rawValue ?? 100) < 100)
            Button("Reject All Changes") { state?.reviewAll(accept: false) }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled((state?.semanticZoomStop.rawValue ?? 100) < 100)
            Divider()
            Button((state?.showHistory ?? false) ? "Hide History" : "Show History") {
                NotificationCenter.default.post(name: .ipadToggleHistory, object: nil)
            }
            .keyboardShortcut("h", modifiers: [.command, .option])
        }
        CommandMenu("Agent") {
            Button("Run Prompt") { Task { await state?.editor.submitCurrentParagraph() } }
                .keyboardShortcut(.return, modifiers: .command)
            Button("Stop All") { state?.stopAll() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!(state?.busy ?? false))
            Divider()
            Picker("Tools", selection: Binding(get: { state?.toolPolicy ?? .research }, set: { state?.toolPolicy = $0 })) {
                ForEach(AgentToolPolicy.allCases) { Text($0.title).tag($0) }
            }
        }
    }

    @ViewBuilder
    private var formatItems: some View {
        Group {
            Button("Body") { Task { await state?.editor.format("paragraph") } }
                .keyboardShortcut("0", modifiers: [.command, .shift])
            Button("Heading 1") { Task { await state?.editor.format("h1") } }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("Heading 2") { Task { await state?.editor.format("h2") } }
                .keyboardShortcut("2", modifiers: [.command, .option])
            Button("Heading 3") { Task { await state?.editor.format("h3") } }
                .keyboardShortcut("3", modifiers: [.command, .option])
            Divider()
            Button("Bold") { Task { await state?.editor.format("bold") } }.keyboardShortcut("b")
            Button("Italic") { Task { await state?.editor.format("italic") } }.keyboardShortcut("i")
            Button("Underline") { Task { await state?.editor.format("underline") } }.keyboardShortcut("u")
            Divider()
            Button("Bulleted List") { Task { await state?.editor.format("bullets") } }
                .keyboardShortcut("8", modifiers: [.command, .shift])
            Button("Numbered List") { Task { await state?.editor.format("numbers") } }
                .keyboardShortcut("7", modifiers: [.command, .shift])
            Button("Checklist") { Task { await state?.editor.format("checklist") } }
                .keyboardShortcut("9", modifiers: [.command, .shift])
            Button("Toggle Checked") { Task { await state?.editor.format("toggleCheck") } }
                .keyboardShortcut("x", modifiers: [.command, .shift])
            Divider()
            Button("Clear Inline Formatting") { Task { await state?.editor.format("removeFormat") } }
                .keyboardShortcut("0", modifiers: [.command, .option, .shift])
        }
        .disabled((state?.semanticZoomStop.rawValue ?? 100) < 100)
    }

    @ViewBuilder
    private var viewItems: some View {
        Button("Shorter Document") { state?.stepSemanticZoom(shorter: true) }
            .keyboardShortcut("[", modifiers: [.command, .option])
        Button("Longer Document") { state?.stepSemanticZoom(shorter: false) }
            .keyboardShortcut("]", modifiers: [.command, .option])
        Button("Full Document") { state?.setSemanticZoom(.full) }
            .keyboardShortcut("0", modifiers: [.command, .option])
        Divider()
        Button("Previous Heading") { Task { await state?.editor.navigateHeading(delta: -1) } }
            .keyboardShortcut(.upArrow, modifiers: [.command, .control])
        Button("Next Heading") { Task { await state?.editor.navigateHeading(delta: 1) } }
            .keyboardShortcut(.downArrow, modifiers: [.command, .control])
        Button("Fold Section") { Task { await state?.editor.foldCurrent() } }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .control])
        Button("Unfold Section") { Task { await state?.editor.unfoldCurrent() } }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .control])
        Button("Toggle Fold") { Task { await state?.editor.toggleFoldCurrent() } }
            .keyboardShortcut("/", modifiers: [.command, .control])
        Button("Fold All Sections") { Task { await state?.editor.foldAll() } }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .control, .shift])
        Button("Unfold All Sections") { Task { await state?.editor.unfoldAll() } }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .control, .shift])
        Divider()
        Button("Zoom In") { state?.zoomIn() }.keyboardShortcut("+")
        Button("Zoom Out") { state?.zoomOut() }.keyboardShortcut("-")
        Button("Actual Size") { state?.resetZoom() }.keyboardShortcut("0")
        Divider()
        Button((state?.showOutline ?? true) ? "Hide Outline" : "Show Outline") { state?.showOutline.toggle() }
            .keyboardShortcut("o", modifiers: [.command, .control])
        Button((state?.zenMode ?? false) ? "Exit Zen Mode" : "Enter Zen Mode") { state?.toggleZenMode() }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        Button("Show Agent") { NotificationCenter.default.post(name: .ipadToggleAgent, object: nil) }
            .keyboardShortcut("i", modifiers: [.command, .option])
    }
}

extension Notification.Name {
    static let ipadNewDocument = Notification.Name("ipadNewDocument")
    static let ipadImportDocument = Notification.Name("ipadImportDocument")
    static let ipadExportHTML = Notification.Name("ipadExportHTML")
    static let ipadShareMarkdown = Notification.Name("ipadShareMarkdown")
    static let ipadInsertPhoto = Notification.Name("ipadInsertPhoto")
    static let ipadToggleAgent = Notification.Name("ipadToggleAgent")
    static let ipadToggleHistory = Notification.Name("ipadToggleHistory")
    static let ipadNewWindow = Notification.Name("ipadNewWindow")
}
