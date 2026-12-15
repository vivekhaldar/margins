import Foundation
@testable import MarginsCore

private final class RecordingDelivery: AgentNotificationDelivery {
    var isAvailable: Bool
    var authRequests = 0
    var delivered: [AgentNotificationPayload] = []
    var cleared: [URL] = []

    init(isAvailable: Bool = true) { self.isAvailable = isAvailable }
    func requestAuthorization() { authRequests += 1 }
    func deliver(_ payload: AgentNotificationPayload) { delivered.append(payload) }
    func removeDelivered(forDocumentURL url: URL) { cleared.append(url) }
}

private func scratchDefaults(_ label: String) -> (UserDefaults, String) {
    let name = "margins-\(label)-\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
}

func runAgentNotificationEngineTests() {
    let docURL = URL(fileURLWithPath: "/tmp/notify/Draft Plan.margins")

    test("AgentNotificationPreferences default on and respect explicit values") {
        let (defaults, name) = scratchDefaults("notify-prefs")
        defer { defaults.removePersistentDomain(forName: name) }
        check(AgentNotificationPreferences.notifyOnFinish(in: defaults), "notify defaults on")
        check(AgentNotificationPreferences.playSound(in: defaults), "sound defaults on")
        check(AgentNotificationPreferences.onlyWhenInBackground(in: defaults), "background-only defaults on")
        defaults.set(false, forKey: AgentNotificationPreferences.notifyOnFinishKey)
        defaults.set(false, forKey: AgentNotificationPreferences.playSoundKey)
        defaults.set(false, forKey: AgentNotificationPreferences.onlyWhenInBackgroundKey)
        check(!AgentNotificationPreferences.notifyOnFinish(in: defaults), "notify opt-out")
        check(!AgentNotificationPreferences.playSound(in: defaults), "sound opt-out")
        check(!AgentNotificationPreferences.onlyWhenInBackground(in: defaults), "background-only opt-out")
        defaults.set(true, forKey: AgentNotificationPreferences.playSoundKey)
        check(AgentNotificationPreferences.playSound(in: defaults), "explicit true is honoured")
    }

    test("AgentNotificationCoordinator.makePayload picks body text per outcome") {
        func body(_ outcome: AgentNotificationOutcome) -> String {
            AgentNotificationCoordinator.makePayload(documentURL: docURL, step: 3, intentID: nil, threadID: nil,
                                                     outcome: outcome, playSound: false).body
        }
        check(body(.completed(hasEdits: true, summary: "  Tightened\n intro ", slug: "slug", reply: "r")) == "Tightened intro",
              "edits use the collapsed summary")
        check(body(.completed(hasEdits: true, summary: " ", slug: "tighten intro", reply: "r")) == "tighten intro",
              "edits fall back to the slug")
        check(body(.completed(hasEdits: true, summary: "", slug: "", reply: "reply only")) == "Changes ready to review.",
              "edits never use the reply")
        check(body(.completed(hasEdits: false, summary: "s", slug: "g", reply: "It is accurate.")) == "It is accurate.",
              "no-edit runs prefer the reply")
        check(body(.completed(hasEdits: false, summary: "", slug: "", reply: "")) == "Agent finished.",
              "no-edit fallback")
        check(body(.failed(error: "\n\t")) == "The agent run failed.", "blank error falls back")
        check(body(.permissionNeeded(title: "Run command", detail: "")) == "Run command", "permission title alone")
        check(body(.permissionNeeded(title: "", detail: "")) == "An agent tool call is waiting for approval.",
              "permission fallback")
        check(body(.permissionNeeded(title: "Run  command", detail: "rm -rf\nbuild")) == "Run command — rm -rf build",
              "permission joins collapsed title and detail")
    }

    test("AgentNotificationCoordinator.makePayload titles, identifiers and truncation") {
        let completed = AgentNotificationCoordinator.makePayload(
            documentURL: docURL, step: 4, intentID: nil, threadID: nil,
            outcome: .completed(hasEdits: false, summary: "", slug: "", reply: "ok"), playSound: true)
        let failed = AgentNotificationCoordinator.makePayload(
            documentURL: docURL, step: 4, intentID: nil, threadID: nil, outcome: .failed(error: "boom"), playSound: false)
        let permission = AgentNotificationCoordinator.makePayload(
            documentURL: docURL, step: 4, intentID: nil, threadID: nil,
            outcome: .permissionNeeded(title: "t", detail: "d"), playSound: false)
        check(completed.title == "Draft Plan", "completed title is the document name")
        check(failed.title == "Draft Plan · Agent failed", "failure title")
        check(permission.title == "Draft Plan · Approval needed", "permission title")
        check(completed.playSound && !failed.playSound, "playSound passes through")
        check(completed.identifier.hasSuffix(".step-4") && completed.identifier.hasPrefix("margins.agent."), "identifier shape")
        check(completed.identifier == failed.identifier, "completion and failure share one slot per step")
        check(permission.identifier == completed.identifier + ".permission", "permission uses its own slot")

        let sameDoc = URL(fileURLWithPath: "/tmp/notify/./sub/../Draft Plan.margins")
        let alias = AgentNotificationCoordinator.makePayload(documentURL: sameDoc, step: 4, intentID: nil, threadID: nil,
                                                             outcome: .failed(error: "x"), playSound: false)
        check(alias.identifier == failed.identifier, "identifier is stable across equivalent paths")
        check(alias.documentURL == docURL.standardizedFileURL, "payload URL is standardized")
        let other = AgentNotificationCoordinator.makePayload(documentURL: URL(fileURLWithPath: "/tmp/other.margins"), step: 4,
                                                             intentID: nil, threadID: nil, outcome: .failed(error: "x"), playSound: false)
        check(other.identifier != failed.identifier, "different documents get different identifiers")

        let unnamed = AgentNotificationCoordinator.makePayload(documentURL: URL(fileURLWithPath: "/"), step: 1, intentID: nil,
                                                               threadID: nil, outcome: .failed(error: "x"), playSound: false)
        check(unnamed.title.hasSuffix("· Agent failed") && !unnamed.title.hasPrefix(" "), "root path still yields a title")

        let long = String(repeating: "word ", count: 100)
        let truncated = AgentNotificationCoordinator.makePayload(documentURL: docURL, step: 1, intentID: nil, threadID: nil,
                                                                 outcome: .failed(error: long), playSound: false)
        check(truncated.body.count <= 180, "body capped at 180 characters")
        check(truncated.body.hasSuffix("…") && !truncated.body.hasSuffix(" …"), "truncated body ends with a tight ellipsis")
        let exact = String(repeating: "a", count: 180)
        let untouched = AgentNotificationCoordinator.makePayload(documentURL: docURL, step: 1, intentID: nil, threadID: nil,
                                                                 outcome: .failed(error: exact), playSound: false)
        check(untouched.body == exact, "body at the limit is not truncated")
    }

    test("AgentNotificationCoordinator gating by preferences, focus and availability") {
        let (defaults, name) = scratchDefaults("notify-gating")
        defer { defaults.removePersistentDomain(forName: name) }
        let delivery = RecordingDelivery()
        let coordinator = AgentNotificationCoordinator(delivery: delivery, defaults: defaults)
        let outcome = AgentNotificationOutcome.failed(error: "boom")
        let intentID = UUID(), threadID = UUID()

        defaults.set(false, forKey: AgentNotificationPreferences.onlyWhenInBackgroundKey)
        coordinator.notify(documentURL: docURL, step: 1, intentID: intentID, threadID: threadID, outcome: outcome, isDocumentFocused: true)
        check(delivery.delivered.count == 1, "focused document still notified when background-only is off")
        check(delivery.delivered.first?.intentID == intentID && delivery.delivered.first?.threadID == threadID, "IDs carried")

        defaults.set(false, forKey: AgentNotificationPreferences.playSoundKey)
        coordinator.notify(documentURL: docURL, step: 2, outcome: outcome, isDocumentFocused: false)
        check(delivery.delivered.last?.playSound == false, "sound preference read at delivery time")

        defaults.set(false, forKey: AgentNotificationPreferences.notifyOnFinishKey)
        coordinator.notify(documentURL: docURL, step: 3, outcome: outcome, isDocumentFocused: false)
        check(delivery.delivered.count == 2, "notifications off suppresses delivery")
        coordinator.requestAuthorizationIfNeeded()
        check(delivery.authRequests == 0, "no authorization prompt while notifications are off")
        coordinator.requestAuthorizationIfNeeded(force: true)
        check(delivery.authRequests == 1, "forced authorization ignores the preference")
        defaults.set(true, forKey: AgentNotificationPreferences.notifyOnFinishKey)
        coordinator.requestAuthorizationIfNeeded()
        check(delivery.authRequests == 1, "a forced request counts as the one lazy request")
        coordinator.requestAuthorizationIfNeeded(force: true)
        check(delivery.authRequests == 2, "force always re-requests")

        coordinator.clearNotifications(forDocumentURL: docURL)
        check(delivery.cleared == [docURL], "clear forwards the document URL")
        delivery.isAvailable = false
        coordinator.clearNotifications(forDocumentURL: docURL)
        coordinator.requestAuthorizationIfNeeded(force: true)
        coordinator.notify(documentURL: docURL, step: 9, outcome: outcome, isDocumentFocused: false)
        check(delivery.cleared.count == 1 && delivery.authRequests == 2 && delivery.delivered.count == 2,
              "unavailable delivery is a no-op for every entry point")
    }
}
