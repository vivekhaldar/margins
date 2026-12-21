import Foundation
import MarginsCore
import MarginsShared
import UIKit
import UserNotifications

/// Native iPadOS notification delivery for agent completion, matching the Mac notification settings.
@MainActor
final class IPadAgentNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = IPadAgentNotifications()

    private let delivery = IPadNotificationDelivery()
    let coordinator: AgentNotificationCoordinator

    override init() {
        coordinator = AgentNotificationCoordinator(delivery: delivery, defaults: .standard)
        super.init()
    }

    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorizationIfNeeded(force: Bool = false) {
        coordinator.requestAuthorizationIfNeeded(force: force)
    }

    func clearNotifications(forDocumentURL url: URL) {
        coordinator.clearNotifications(forDocumentURL: url)
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    func openSystemNotificationSettings() {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let playSound = (notification.request.content.userInfo["playSound"] as? Bool) ?? true
        completionHandler(playSound ? [.banner, .sound] : [.banner])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let urlString = userInfo["documentURL"] as? String
        let threadID = (userInfo["threadID"] as? String).flatMap(UUID.init(uuidString:))
        let intentID = (userInfo["intentID"] as? String).flatMap(UUID.init(uuidString:))
        Task { @MainActor in
            if let urlString, let url = URL(string: urlString) {
                IPadDocumentHost.shared.focus(url, threadID: threadID, intentID: intentID)
            }
            completionHandler()
        }
    }
}

private final class IPadNotificationDelivery: AgentNotificationDelivery {
    var isAvailable: Bool { true }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func deliver(_ payload: AgentNotificationPayload) {
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        if payload.playSound { content.sound = .default }
        var userInfo: [AnyHashable: Any] = [
            "documentURL": payload.documentURL.absoluteString,
            "playSound": payload.playSound,
        ]
        if let threadID = payload.threadID { userInfo["threadID"] = threadID.uuidString }
        if let intentID = payload.intentID { userInfo["intentID"] = intentID.uuidString }
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: payload.identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func removeDelivered(forDocumentURL url: URL) {
        let target = url.standardizedFileURL.absoluteString
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { notifications in
            let ids = notifications.compactMap { item -> String? in
                guard (item.request.content.userInfo["documentURL"] as? String) == target else { return nil }
                return item.request.identifier
            }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }
}
