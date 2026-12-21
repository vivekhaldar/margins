import MarginsShared
import SwiftUI
import UIKit
import WebKit

/// Wraps `EditorBridge.webView` on iPadOS with a custom `inputAccessoryView` formatting/prompt bar
/// and native edit-menu actions ("Ask Margins", "Start Thread", "Rewrite", "Run Prompt").
struct IPadEditorWebView: UIViewRepresentable {
    let bridge: EditorBridge
    let onAskMargins: (String) -> Void
    let onRewriteSelection: (String) -> Void
    let onStartThread: () -> Void
    let onRequestQuickPrompt: () -> Void
    let onRunPrompt: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            bridge: bridge,
            onAskMargins: onAskMargins,
            onRewriteSelection: onRewriteSelection,
            onStartThread: onStartThread,
            onRequestQuickPrompt: onRequestQuickPrompt,
            onRunPrompt: onRunPrompt
        )
    }

    func makeUIView(context: Context) -> IPadEditorContainerView {
        let container = IPadEditorContainerView(webView: bridge.webView, coordinator: context.coordinator)
        context.coordinator.attach(to: container)
        return container
    }

    func updateUIView(_ uiView: IPadEditorContainerView, context: Context) {
        context.coordinator.onAskMargins = onAskMargins
        context.coordinator.onRewriteSelection = onRewriteSelection
        context.coordinator.onStartThread = onStartThread
        context.coordinator.onRequestQuickPrompt = onRequestQuickPrompt
        context.coordinator.onRunPrompt = onRunPrompt
    }

    @MainActor
    final class Coordinator: NSObject, UIEditMenuInteractionDelegate {
        let bridge: EditorBridge
        var onAskMargins: (String) -> Void
        var onRewriteSelection: (String) -> Void
        var onStartThread: () -> Void
        var onRequestQuickPrompt: () -> Void
        var onRunPrompt: () -> Void
        private var editMenuInteraction: UIEditMenuInteraction?

        init(
            bridge: EditorBridge,
            onAskMargins: @escaping (String) -> Void,
            onRewriteSelection: @escaping (String) -> Void,
            onStartThread: @escaping () -> Void,
            onRequestQuickPrompt: @escaping () -> Void,
            onRunPrompt: @escaping () -> Void
        ) {
            self.bridge = bridge
            self.onAskMargins = onAskMargins
            self.onRewriteSelection = onRewriteSelection
            self.onStartThread = onStartThread
            self.onRequestQuickPrompt = onRequestQuickPrompt
            self.onRunPrompt = onRunPrompt
        }

        func attach(to container: IPadEditorContainerView) {
            let interaction = UIEditMenuInteraction(delegate: self)
            container.addInteraction(interaction)
            bridge.webView.addInteraction(UIEditMenuInteraction(delegate: self))
            editMenuInteraction = interaction
            IPadWebViewAccessory.install(container.accessoryToolbar, on: bridge.webView)
        }

        func buildAccessoryToolbar() -> UIToolbar {
            let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
            toolbar.items = [
                barButton(systemName: "bold", title: "Bold", action: #selector(toggleBold)),
                barButton(systemName: "italic", title: "Italic", action: #selector(toggleItalic)),
                barButton(systemName: "underline", title: "Underline", action: #selector(toggleUnderline)),
                barButton(systemName: "textformat.size", title: "Heading", action: #selector(toggleHeading)),
                barButton(systemName: "list.bullet", title: "Bullets", action: #selector(toggleBullets)),
                barButton(systemName: "list.number", title: "Numbers", action: #selector(toggleNumbers)),
                barButton(systemName: "checklist", title: "Checklist", action: #selector(toggleChecklist)),
                barButton(systemName: "link", title: "Link", action: #selector(insertLink)),
                UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
                UIBarButtonItem(title: "Run Prompt", style: .done, target: self, action: #selector(runPrompt)),
                UIBarButtonItem(title: "Ask", style: .plain, target: self, action: #selector(quickPrompt)),
                barButton(systemName: "keyboard.chevron.compact.down", title: "Dismiss", action: #selector(dismissKeyboard))
            ]
            toolbar.sizeToFit()
            return toolbar
        }

        private func barButton(systemName: String, title: String, action: Selector) -> UIBarButtonItem {
            let item = UIBarButtonItem(image: UIImage(systemName: systemName), style: .plain, target: self, action: action)
            item.accessibilityLabel = title
            return item
        }

        @objc private func toggleBold() { Task { await bridge.format("bold") } }
        @objc private func toggleItalic() { Task { await bridge.format("italic") } }
        @objc private func toggleUnderline() { Task { await bridge.format("underline") } }
        @objc private func toggleHeading() { Task { await bridge.format("h2") } }
        @objc private func toggleBullets() { Task { await bridge.format("bullets") } }
        @objc private func toggleNumbers() { Task { await bridge.format("numbers") } }
        @objc private func toggleChecklist() { Task { await bridge.format("checklist") } }
        @objc private func insertLink() { Task { await bridge.editLink() } }
        @objc private func quickPrompt() { onRequestQuickPrompt() }
        @objc private func runPrompt() { onRunPrompt() }
        @objc private func dismissKeyboard() {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }

        func editMenuInteraction(
            _ interaction: UIEditMenuInteraction,
            menuFor configuration: UIEditMenuConfiguration,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            let ask = UIAction(title: "Ask Margins", image: UIImage(systemName: "sparkles")) { [weak self] _ in
                self?.runWithSelectedText { self?.onAskMargins($0) }
            }
            let thread = UIAction(title: "Start Thread", image: UIImage(systemName: "text.bubble")) { [weak self] _ in
                self?.onStartThread()
            }
            let rewrite = UIAction(title: "Rewrite", image: UIImage(systemName: "wand.and.stars")) { [weak self] _ in
                self?.runWithSelectedText { self?.onRewriteSelection($0) }
            }
            let run = UIAction(title: "Run Prompt", image: UIImage(systemName: "play.fill")) { [weak self] _ in
                self?.onRunPrompt()
            }
            let marginsMenu = UIMenu(title: "Margins", options: .displayInline, children: [ask, thread, rewrite, run])
            return UIMenu(children: [marginsMenu] + suggestedActions)
        }

        private func runWithSelectedText(_ action: @escaping @MainActor (String) -> Void) {
            Task { @MainActor in
                let text = (try? await bridge.webView.evaluateJavaScript(
                    "window.margins && window.margins.selectedText ? window.margins.selectedText() : (window.getSelection()?.toString() || '')"
                )) as? String ?? ""
                action(text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }
}

final class IPadEditorContainerView: UIView {
    let accessoryToolbar: UIToolbar

    init(webView: WKWebView, coordinator: IPadEditorWebView.Coordinator) {
        self.accessoryToolbar = coordinator.buildAccessoryToolbar()
        super.init(frame: .zero)
        backgroundColor = .clear
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.scrollView.keyboardDismissMode = .interactive
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var inputAccessoryView: UIView? { accessoryToolbar }
}

/// WKWebView's first responder is an internal WKContentView; attach the formatting bar there.
enum IPadWebViewAccessory {
    static func install(_ toolbar: UIToolbar, on webView: WKWebView) {
        guard let content = webView.scrollView.subviews.first(where: {
            NSStringFromClass(type(of: $0)).contains("WKContent")
        }) else { return }
        let contentClass: AnyClass = type(of: content)
        let selector = #selector(getter: UIResponder.inputAccessoryView)
        let block: @convention(block) (AnyObject) -> UIView? = { _ in toolbar }
        let imp = imp_implementationWithBlock(block)
        class_replaceMethod(contentClass, selector, imp, "@@:")
    }
}
