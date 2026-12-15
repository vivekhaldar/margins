import Foundation
import MarginsCore
@testable import MarginsShared

@MainActor
func runAppStateTargetTests() {
    test("AppState toggles between local and cloud targets and remembers both") {
        let a = ProviderConfig(kind: .codex, name: "A"), b = ProviderConfig(kind: .claudeCode, name: "B")
        let f = AppStateFixture { d in d.set(try? JSONEncoder().encode([a, b]), forKey: "providers") }
        defer { f.tearDown() }
        let s = f.state
        check(s.activeProvider == a && !s.isCloudTarget && s.activeCloudBackend == nil, "starts local")
        s.agentTarget = .local(b.id)
        check(s.lastLocalProviderID == b.id && f.defaults.string(forKey: "activeProvider") == b.id.uuidString,
              "choosing a local provider is remembered and persisted")
        s.toggleLocalCloudTarget()
        check(s.agentTarget == .cloud(.copilot) && s.isCloudTarget && s.activeProvider == nil, "toggle goes to the last cloud backend")
        s.agentTarget = .cloud(.amp)
        check(s.lastCloudBackend == .amp && f.defaults.string(forKey: "lastCloudBackend") == "amp", "cloud choice persisted")
        s.toggleLocalCloudTarget()
        check(s.agentTarget == .local(b.id), "toggle returns to the last local provider")
        s.toggleLocalCloudTarget()
        check(s.agentTarget == .cloud(.amp), "and back to the last cloud backend")
        check(s.label(a) == "A" && s.label(ProviderConfig(kind: .codex, name: "C", model: "m")) == "C · m", "provider labels")
    }

    test("AppState reconciles the target when providers or backends are disabled") {
        let a = ProviderConfig(kind: .codex, name: "A"), b = ProviderConfig(kind: .claudeCode, name: "B")
        let f = AppStateFixture { d in d.set(try? JSONEncoder().encode([a, b]), forKey: "providers") }
        defer { f.tearDown() }
        let s = f.state
        s.agentTarget = .local(b.id)
        s.providers[1].enabled = false
        check(s.agentTarget == .local(a.id) && s.lastLocalProviderID == a.id, "disabling the active provider falls back")
        check(s.enabledProviders == [s.providers[0]], "enabled providers filtered")
        let saved = f.defaults.data(forKey: "providers").flatMap { try? JSONDecoder().decode([ProviderConfig].self, from: $0) }
        check(saved?.last?.enabled == false, "provider edits persisted")

        s.agentTarget = .cloud(.amp)
        s.enabledCloudBackends = [.copilot]
        check(s.agentTarget == .local(a.id), "disabling the active cloud backend returns to local")
        check(f.defaults.stringArray(forKey: "enabledCloudBackends") == ["copilot"], "enabled backends persisted in case order")
        s.toggleLocalCloudTarget()
        check(s.agentTarget == .cloud(.copilot), "toggle skips a disabled last-used backend")
        s.enabledCloudBackends = []
        check(s.agentTarget == .local(a.id), "no cloud backends leaves only local")
        s.toggleLocalCloudTarget()
        check(s.agentTarget == .local(a.id), "toggle is a no-op without cloud backends")
    }

    test("AppState static preference readers") {
        let suite = "margins-app-readers-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        check(AppState.readEnabledCloudBackends(d) == Set(CloudBackend.allCases), "missing key enables all")
        d.set([String](), forKey: "enabledCloudBackends")
        check(AppState.readEnabledCloudBackends(d).isEmpty, "an explicit empty list disables all")
        check(AppState.readCloudPRPolicy(d) == .auto, "PR policy default")
        d.set("always", forKey: "cloudPRPolicy")
        check(AppState.readCloudPRPolicy(d) == .always, "PR policy read")
        check(AppState.readCloudPRDecisionModel(d) == CloudPRDecisionModel(), "decision model default")
        d.set(Data("{".utf8), forKey: CloudPRDecisionModel.defaultsKey)
        check(AppState.readCloudPRDecisionModel(d) == CloudPRDecisionModel(), "corrupt decision model falls back")
    }
}
