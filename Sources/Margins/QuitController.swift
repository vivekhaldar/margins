import AppKit
import MarginsCore

/// Chrome-style ⌘Q handling (press twice or hold to quit) and the running-agent quit confirmation.
@MainActor
final class QuitController {
    static let shared = QuitController()

    private var keyGuard = QuitKeyGuard()
    private var monitor: Any?
    private var holdTimer: Timer?
    private var expireTimer: Timer?
    private lazy var hud = QuitHintHUD()

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            MainActor.assumeIsolated { QuitController.shared.handle(event) ? nil : event }
        }
    }

    /// Returns true when the event was consumed.
    private func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .flagsChanged:
            if !event.modifierFlags.contains(.command) { keyGuard.keyUp() }
            return false
        case .keyUp:
            guard Self.isQuitKey(event, requireCommand: false), keyGuard.isArmed else { return false }
            keyGuard.keyUp()
            return true
        case .keyDown:
            guard Self.isQuitKey(event, requireCommand: true), QuitPreferences.confirmQuitKey() else { return false }
            perform(keyGuard.keyDown(at: Date(), isRepeat: event.isARepeat))
            return true
        default:
            return false
        }
    }

    private static func isQuitKey(_ event: NSEvent, requireCommand: Bool) -> Bool {
        guard event.charactersIgnoringModifiers?.lowercased() == "q" else { return false }
        guard requireCommand else { return true }
        return event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
    }

    private func perform(_ action: QuitKeyGuard.Action) {
        switch action {
        case .none:
            return
        case .showHint:
            hud.show(over: NSApp.keyWindow ?? NSApp.mainWindow)
            schedule(&holdTimer, after: QuitKeyGuard.holdDuration) { $0.perform($0.keyGuard.holdCheck(at: Date())) }
            schedule(&expireTimer, after: QuitKeyGuard.secondPressWindow + 0.05) { controller in
                if controller.keyGuard.expire(at: Date()) { controller.hud.hide() }
            }
        case .quit:
            cancelTimers()
            hud.hide()
            // Leave the event monitor before AppKit runs its terminateLater loop.
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func schedule(_ timer: inout Timer?, after interval: TimeInterval, _ body: @escaping (QuitController) -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { _ in
            MainActor.assumeIsolated { body(QuitController.shared) }
        }
    }

    private func cancelTimers() {
        holdTimer?.invalidate()
        expireTimer?.invalidate()
        holdTimer = nil
        expireTimer = nil
    }

    /// Asks before quitting while local agents are mid-run. Returns false if the author cancels.
    func confirmQuitWithRunningAgents() -> Bool {
        let count = DocumentWindows.shared.activeInterruptibleAgentCount
        guard count > 0 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1 ? "An agent is still running." : "\(count) agents are still running."
        alert.informativeText = "Quitting Margins will stop \(count == 1 ? "it" : "them") and discard any edits still in progress."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Small translucent banner, like Chrome's "Hold ⌘Q to Quit".
@MainActor
private final class QuitHintHUD {
    private lazy var panel: NSPanel = {
        let label = NSTextField(labelWithString: "Press ⌘Q again or hold it to quit")
        label.font = .systemFont(ofSize: 17, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: background.centerYAnchor),
        ])
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 64),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.contentView = background
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        return panel
    }()

    func show(over window: NSWindow?) {
        let area = window?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    func hide() {
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; panel.animator().alphaValue = 0 }, completionHandler: {
            MainActor.assumeIsolated { if self.panel.alphaValue == 0 { self.panel.orderOut(nil) } }
        })
    }
}
