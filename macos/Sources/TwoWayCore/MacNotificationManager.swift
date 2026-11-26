import Foundation
@preconcurrency import UserNotifications

@MainActor
public final class MacNotificationManager: NSObject, ObservableObject {
    public var onActionTriggered: ((NotificationActionPayload) -> Void)?
    private var registeredCategories: Set<String> = []
    private let hasBundle = Bundle.main.bundleIdentifier != nil

    public override init() {
        super.init()
        if hasBundle {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    public func requestAuthorization() {
        guard hasBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    public func present(_ event: NotificationEventPayload, iconURL: URL?) {
        guard hasBundle else { return }
        let center = UNUserNotificationCenter.current()

        // Register category with inline reply / actions prior to delivery
        let categoryId = Self.categoryId(for: event)
        if !registeredCategories.contains(categoryId) {
            let unActions = event.actions.map { spec -> UNNotificationAction in
                if spec.isQuickReply {
                    return UNTextInputNotificationAction(
                        identifier: spec.actionKey,
                        title: spec.title,
                        options: [],
                        textInputButtonTitle: "Send",
                        textInputPlaceholder: "Reply..."
                    )
                }
                return UNNotificationAction(identifier: spec.actionKey, title: spec.title, options: [])
            }
            let category = UNNotificationCategory(
                identifier: categoryId,
                actions: unActions,
                intentIdentifiers: [],
                options: [.customDismissAction]
            )
            registeredCategories.insert(categoryId)
            center.getNotificationCategories { existing in
                var updated = existing
                updated.insert(category)
                center.setNotificationCategories(updated)
            }
        }

        let content = UNMutableNotificationContent()
        content.title = "\(event.appName) • \(event.title)"
        content.body = event.isSensitive
            ? "[Sensitive notification: Content protected by Android]"
            : event.body
        content.categoryIdentifier = categoryId
        content.userInfo = ["notificationKey": event.notificationKey]

        if let iconURL, let attachment = try? UNNotificationAttachment(
            identifier: "app-icon-\(event.iconHash)",
            url: iconURL,
            options: nil
        ) {
            content.attachments = [attachment]
        }

        let request = UNNotificationRequest(
            identifier: event.notificationKey,
            content: content,
            trigger: nil
        )
        center.add(request)
    }

    public func remove(notificationKey: String) {
        guard hasBundle else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [notificationKey])
    }

    private static func categoryId(for event: NotificationEventPayload) -> String {
        let keys = event.actions.map { "\($0.actionKey):\($0.isQuickReply)" }.joined(separator: "|")
        return "twoway.\(event.packageName).\(keys.hashValue)"
    }
}

extension MacNotificationManager: UNUserNotificationCenterDelegate {
    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let notifKey = response.notification.request.content.userInfo["notificationKey"] as? String
            ?? response.notification.request.identifier
        let actionKey = response.actionIdentifier
        let replyText = (response as? UNTextInputNotificationResponse)?.userText ?? ""

        if actionKey != UNNotificationDefaultActionIdentifier {
            let payload = NotificationActionPayload(
                notificationKey: notifKey,
                actionKey: actionKey,
                replyText: replyText
            )
            Task { @MainActor [weak self] in
                self?.onActionTriggered?(payload)
            }
        }
        completionHandler()
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
