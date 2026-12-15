import Foundation
import MarginsCore
@testable import MarginsShared

@MainActor
func runAppStatePreferencesTests() {
    test("AppState defaults with empty preferences") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        check(s.zoom == 1.0 && s.showOutline && s.toolPolicy == .research, "zoom, outline and tool policy defaults")
        check(s.providers.map(\.kind) == ProviderConfig.defaults.map(\.kind), "built-in provider list when none are saved")
        check(s.agentTarget == .local(s.providers[0].id), "first provider is the initial target")
        check(s.enabledCloudBackends == Set(CloudBackend.allCases), "all cloud backends enabled by default")
        check(s.cloudPRPolicy == .auto && s.lastCloudBackend == .copilot, "cloud defaults")
        check(s.cloudModel.isEmpty && s.cloudDefaultModel.isEmpty && !s.ampDetached && !s.ampDefaultDetached, "cloud launch defaults")
        check(s.fontPreferences == FontPreferences(), "default fonts")
        check(s.selectedThemeID == MarginsTheme.defaultID && s.appearanceMode == .system, "theme defaults")
        check(!s.zenTypewriter && !s.zenParagraphFocus && !s.zenMode, "zen defaults")
        check(f.services.appearances.last == .system, "appearance applied through PlatformServices on launch")
        check(s.fileURL == f.directory.appendingPathComponent("Untitled.margins"), "injected untitled URL used")
        check(s.interruptibleAgentCount == 0 && !s.hasUnsavedLocalEdits, "nothing running or unsaved")
    }

    test("AppState restores saved preferences") {
        let codex = ProviderConfig(kind: .codex, name: "My Codex", model: "gpt-x")
        let claude = ProviderConfig(kind: .claudeCode, name: "Claude")
        let f = AppStateFixture { d in
            d.set(try? JSONEncoder().encode([claude, codex]), forKey: "providers")
            d.set(codex.id.uuidString, forKey: "activeProvider")
            d.set("amp", forKey: "lastCloudBackend")
            d.set(["amp", "bogus"], forKey: "enabledCloudBackends")
            d.set("never", forKey: "cloudPRPolicy")
            d.set(true, forKey: "ampDefaultDetached")
            d.set("claude-opus-5.5", forKey: "cloudDefaultModel")
            d.set(try? JSONEncoder().encode(FontPreferences(documentFont: "Georgia", uiFont: FontPreferences.systemRounded)),
                  forKey: "fontPreferences")
            d.set(false, forKey: "showOutline")
            d.set("full", forKey: "toolPolicy")
            d.set(1.5, forKey: "zoom")
            d.set("dark", forKey: "appearanceMode")
            d.set(true, forKey: "zenTypewriterMode")
            d.set(true, forKey: "zenParagraphFocus")
        }
        defer { f.tearDown() }
        let s = f.state
        check(s.providers == [claude, codex], "saved providers")
        check(s.agentTarget == .local(codex.id) && s.lastLocalProviderID == codex.id, "saved active provider")
        check(s.lastCloudBackend == .amp && s.enabledCloudBackends == [.amp], "cloud backends, unknown names dropped")
        check(s.cloudPRPolicy == .never, "PR policy")
        check(s.ampDetached && s.ampDefaultDetached, "Amp detached default seeds the next launch")
        check(s.cloudModel == "claude-opus-5.5" && s.cloudDefaultModel == "claude-opus-5.5", "cloud model default seeds the next launch")
        check(s.fontPreferences.documentFont == "Georgia" && s.fontPreferences.uiFont == FontPreferences.systemRounded, "fonts")
        check(!s.showOutline && s.toolPolicy == .full && s.zoom == 1.5, "outline, tool policy and zoom")
        check(s.appearanceMode == .dark && f.services.appearances.last == .dark, "appearance restored and applied")
        check(s.zenTypewriter && s.zenParagraphFocus, "zen options")
    }

    test("AppState falls back when saved preferences are invalid") {
        let only = ProviderConfig(kind: .pi, name: "Pi", enabled: false)
        let enabled = ProviderConfig(kind: .codex, name: "Codex")
        let f = AppStateFixture { d in
            d.set(Data("not json".utf8), forKey: "fontPreferences")
            d.set(try? JSONEncoder().encode([only, enabled]), forKey: "providers")
            d.set(only.id.uuidString, forKey: "activeProvider")
            d.set("bogus", forKey: "toolPolicy")
            d.set("bogus", forKey: "lastCloudBackend")
            d.set("bogus", forKey: "cloudPRPolicy")
            d.set(-2.0, forKey: "zoom")
        }
        defer { f.tearDown() }
        let s = f.state
        check(s.agentTarget == .local(enabled.id), "a disabled saved provider falls back to the first enabled one")
        check(s.fontPreferences == FontPreferences() && s.toolPolicy == .research, "invalid fonts and policy use defaults")
        check(s.lastCloudBackend == .copilot && s.cloudPRPolicy == .auto, "invalid cloud values use defaults")
        check(s.zoom == 1.0, "non-positive saved zoom resets to 100%")

        let empty = AppStateFixture { d in d.set(try? JSONEncoder().encode([ProviderConfig]()), forKey: "providers") }
        defer { empty.tearDown() }
        check(empty.state.providers.map(\.kind) == ProviderConfig.defaults.map(\.kind), "an empty saved list uses the defaults")
    }

    test("AppState zoom steps, clamps and persists") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        s.zoomIn()
        check(s.zoom == 1.1 && f.defaults.double(forKey: "zoom") == 1.1, "zoom in one step and persist")
        check(s.editor.webView.pageZoom == 1.1, "web view zoom follows")
        for _ in 0..<20 { s.zoomIn() }
        check(s.zoom == 3.0, "zoom in stops at 300%")
        s.resetZoom()
        s.zoomOut(); s.zoomOut()
        check(s.zoom == 0.8, "zoom out walks the step list")
        for _ in 0..<20 { s.zoomOut() }
        check(s.zoom == 0.5 && f.defaults.double(forKey: "zoom") == 0.5, "zoom out stops at 50%")

        let odd = AppStateFixture { d in d.set(1.3, forKey: "zoom") }
        defer { odd.tearDown() }
        odd.state.zoomIn()
        check(odd.state.zoom == 1.5, "an off-step saved zoom moves to the next step up")
        let huge = AppStateFixture { d in d.set(9.0, forKey: "zoom") }
        defer { huge.tearDown() }
        check(huge.state.zoom == 3.0, "saved zoom above the maximum is clamped")
    }

    test("AppState persists preference changes") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        s.showOutline = false
        s.toolPolicy = .unrestricted
        s.zenTypewriter = true
        s.appearanceMode = .light
        s.selectedThemeID = "custom-theme"
        s.cloudPRPolicy = .always
        s.fontPreferences = FontPreferences(documentFont: "Menlo")
        check(f.defaults.object(forKey: "showOutline") as? Bool == false, "outline persisted")
        check(f.defaults.string(forKey: "toolPolicy") == "unrestricted", "tool policy persisted")
        check(f.defaults.bool(forKey: "zenTypewriterMode") && !f.defaults.bool(forKey: "zenParagraphFocus"), "zen options persisted")
        check(f.defaults.string(forKey: "appearanceMode") == "light" && f.services.appearances.last == .light, "appearance persisted and applied")
        check(f.defaults.string(forKey: "selectedThemeID") == "custom-theme", "theme persisted")
        check(f.defaults.string(forKey: "cloudPRPolicy") == "always", "PR policy persisted")
        let fonts = f.defaults.data(forKey: "fontPreferences").flatMap { try? JSONDecoder().decode(FontPreferences.self, from: $0) }
        check(fonts?.documentFont == "Menlo", "fonts persisted")
        check(s.activeTheme.id == MarginsTheme.defaultID, "an unknown theme id resolves to the default theme")
        s.effectiveColorScheme = .dark
        check(s.resolvedTheme.scheme == .dark && s.resolvedTheme.palette.isComplete, "resolved theme follows the window appearance")
    }

    test("AppState cloud defaults carry over to the next launch only while untouched") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        s.cloudDefaultModel = "gpt-6.1-sol"
        check(s.cloudModel == "gpt-6.1-sol" && f.defaults.string(forKey: "cloudDefaultModel") == "gpt-6.1-sol",
              "an untouched launch model follows the new default")
        s.cloudModel = "custom-model"
        s.cloudDefaultModel = "claude-sonnet-5"
        check(s.cloudModel == "custom-model", "a launch model the author picked is kept")
        s.ampDefaultDetached = true
        check(s.ampDetached && f.defaults.bool(forKey: "ampDefaultDetached"), "untouched Amp detach follows the default")
    }
}
