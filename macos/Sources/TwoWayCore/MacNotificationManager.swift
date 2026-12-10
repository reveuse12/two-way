import Foundation
import AppKit
@preconcurrency import UserNotifications

@MainActor
public final class MacNotificationManager: NSObject, ObservableObject {
    @Published public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published public private(set) var lastDeliveryError: String?

    public var onActionTriggered: ((NotificationActionPayload) -> Void)?
    public var onNotificationDismissed: ((String) -> Void)?
    public var onNotificationViewed: ((String) -> Void)?
    public var onCallActionTriggered: ((String, CallActionPayload.Action) -> Void)?
    public var onCallNotificationCleared: ((String) -> Void)?
    private var registeredCategories: Set<String> = []
    private let hasBundle = Bundle.main.bundleIdentifier != nil

    public override init() {
        super.init()
        if hasBundle {
            UNUserNotificationCenter.current().delegate = self
            refreshAuthorizationStatus()
        }
    }

    public func refreshAuthorizationStatus() {
        guard hasBundle else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor [weak self] in
                self?.authorizationStatus = status
            }
        }
    }

    public func requestAuthorization() {
        guard hasBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
            Task { @MainActor [weak self] in
                if let error {
                    self?.lastDeliveryError = error.localizedDescription
                } else if !granted {
                    self?.lastDeliveryError = "Notifications permission not granted in System Settings"
                } else {
                    self?.lastDeliveryError = nil
                }
                self?.refreshAuthorizationStatus()
            }
        }
    }

    public func sendTestNotification() {
        let sample = NotificationEventPayload(
            notificationKey: "twoway-test-\(UUID().uuidString)",
            packageName: "com.twoway.mac",
            appName: "Messages",
            iconHash: "",
            title: "TwoWay Test",
            body: "Your MacBook is ready to receive Android notifications.",
            isSensitive: false,
            actions: [NotificationActionSpec(actionKey: "reply_0", title: "Reply", isQuickReply: true)]
        )
        present(sample, iconURL: nil)
    }

    public func present(_ event: NotificationEventPayload, iconURL: URL?) {
        guard hasBundle else { return }
        let center = UNUserNotificationCenter.current()
        let categoryId = Self.categoryId(for: event)

        let content = UNMutableNotificationContent()
        content.title = event.appName.isEmpty ? event.title : event.appName
        if !event.appName.isEmpty && !event.title.isEmpty {
            content.subtitle = event.title
        }
        content.body = event.isSensitive
            ? "[Sensitive notification: Content protected by Android]"
            : (event.body.isEmpty ? event.title : event.body)
        content.sound = .default
        content.threadIdentifier = "\(event.sourceDeviceId ?? "android"):\(event.packageName)"
        content.interruptionLevel = .active
        content.categoryIdentifier = categoryId
        content.userInfo = ["notificationKey": event.notificationKey]

        if let iconURL {
            let tempIcon = FileManager.default.temporaryDirectory
                .appendingPathComponent("twoway-notif-\(UUID().uuidString).png")
            if (try? FileManager.default.copyItem(at: iconURL, to: tempIcon)) != nil,
               let attachment = try? UNNotificationAttachment(
                   identifier: "app-icon-\(event.iconHash)",
                   url: tempIcon,
                   options: nil
               ) {
                content.attachments = [attachment]
            }
        }

        let request = UNNotificationRequest(
            identifier: event.notificationKey,
            content: content,
            trigger: nil
        )
        let scheduleRequest: @Sendable () -> Void = { [weak self] in
            center.add(request) { error in
                if let error {
                    Task { @MainActor [weak self] in
                        self?.lastDeliveryError = error.localizedDescription
                    }
                }
            }
        }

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
                scheduleRequest()
            }
        } else {
            scheduleRequest()
        }
    }

    public func presentIncomingCall(_ call: CallEventPayload) {
        guard hasBundle else { return }
        let center = UNUserNotificationCenter.current()
        let callCat = "twoway.incoming_call"
        if !registeredCategories.contains(callCat) {
            let answer = UNNotificationAction(identifier: "CALL_ANSWER", title: "Answer", options: [.foreground])
            let decline = UNNotificationAction(identifier: "CALL_DECLINE", title: "Decline", options: [.destructive])
            let category = UNNotificationCategory(
                identifier: callCat,
                actions: [answer, decline],
                intentIdentifiers: [],
                options: [.customDismissAction]
            )
            registeredCategories.insert(callCat)
            center.getNotificationCategories { existing in
                var updated = existing
                updated.insert(category)
                center.setNotificationCategories(updated)
            }
        }

        let content = UNMutableNotificationContent()
        content.title = "Incoming Call"
        content.subtitle = call.callerName.isEmpty ? call.callerNumber : call.callerName
        content.body = call.callerNumber.isEmpty ? "Ringing on Android" : call.callerNumber
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.categoryIdentifier = callCat
        content.userInfo = ["callId": call.callId]

        let request = UNNotificationRequest(
            identifier: "call-\(call.callId)",
            content: content,
            trigger: nil
        )
        center.add(request)
    }

    public func presentReceivedFile(at fileURL: URL, fromDeviceName: String? = nil) {
        guard hasBundle else { return }
        let center = UNUserNotificationCenter.current()
        let fileCat = "twoway.file_received"

        let sizeBytes = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file)
        let folderName = fileURL.deletingLastPathComponent().lastPathComponent

        let content = UNMutableNotificationContent()
        if let name = fromDeviceName, !name.isEmpty {
            content.title = "File from \(name)"
        } else {
            content.title = "File Received"
        }
        content.subtitle = fileURL.lastPathComponent
        content.body = "Saved to \(folderName) (\(sizeText))"
        content.sound = .default
        content.interruptionLevel = .active
        content.categoryIdentifier = fileCat
        content.userInfo = ["receivedFilePath": fileURL.path]

        let request = UNNotificationRequest(
            identifier: "file-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        let scheduleRequest: @Sendable () -> Void = { [weak self] in
            center.add(request) { error in
                if let error {
                    Task { @MainActor [weak self] in
                        self?.lastDeliveryError = error.localizedDescription
                    }
                }
            }
        }

        if !registeredCategories.contains(fileCat) {
            let openAction = UNNotificationAction(identifier: "FILE_OPEN", title: "Open", options: [.foreground])
            let showAction = UNNotificationAction(identifier: "FILE_SHOW", title: "Show in Finder", options: [.foreground])
            let category = UNNotificationCategory(
                identifier: fileCat,
                actions: [openAction, showAction],
                intentIdentifiers: [],
                options: [.customDismissAction]
            )
            registeredCategories.insert(fileCat)
            center.getNotificationCategories { existing in
                var updated = existing
                updated.insert(category)
                center.setNotificationCategories(updated)
                scheduleRequest()
            }
        } else {
            scheduleRequest()
        }
    }

    public func presentBatteryAlert(title: String, body: String, identifier: String) {
        guard hasBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .active
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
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
        let userInfo = response.notification.request.content.userInfo
        let actionKey = response.actionIdentifier

        if let callId = userInfo["callId"] as? String {
            center.removeDeliveredNotifications(withIdentifiers: ["call-\(callId)"])
            if actionKey == "CALL_ANSWER" || actionKey == "CALL_DECLINE" {
                let callAction: CallActionPayload.Action = actionKey == "CALL_ANSWER" ? .answer : .decline
                Task { @MainActor [weak self] in
                    self?.onCallActionTriggered?(callId, callAction)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.onCallNotificationCleared?(callId)
                }
            }
            completionHandler()
            return
        }

        if let filePath = userInfo["receivedFilePath"] as? String {
            let url = URL(fileURLWithPath: filePath)
            if actionKey == "FILE_OPEN" {
                Task { @MainActor in
                    NSWorkspace.shared.open(url)
                }
            } else if actionKey == "FILE_SHOW" || actionKey == UNNotificationDefaultActionIdentifier {
                Task { @MainActor in
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            completionHandler()
            return
        }

        let notifKey = userInfo["notificationKey"] as? String
            ?? response.notification.request.identifier
        let replyText = (response as? UNTextInputNotificationResponse)?.userText ?? ""

        if actionKey == UNNotificationDismissActionIdentifier {
            center.removeDeliveredNotifications(withIdentifiers: [notifKey])
            Task { @MainActor [weak self] in
                self?.onNotificationDismissed?(notifKey)
            }
        } else if actionKey == UNNotificationDefaultActionIdentifier {
            center.removeDeliveredNotifications(withIdentifiers: [notifKey])
            Task { @MainActor [weak self] in
                self?.onNotificationViewed?(notifKey)
            }
        } else {
            if response is UNTextInputNotificationResponse,
               replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                completionHandler()
                return
            }
            center.removeDeliveredNotifications(withIdentifiers: [notifKey])
            let payload = NotificationActionPayload(
                notificationKey: notifKey,
                actionKey: actionKey,
                replyText: replyText
            )
            Task { @MainActor [weak self] in
                self?.onActionTriggered?(payload)
                self?.onNotificationViewed?(notifKey)
            }
        }
        completionHandler()
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
