import Foundation

public struct WireEnvelope: Codable, Sendable {
    public let messageId: String
    public let sequenceId: UInt64
    public let timestamp: Int64
    public let payload: WirePayload

    public init(
        messageId: String = UUID().uuidString,
        sequenceId: UInt64,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        payload: WirePayload
    ) {
        self.messageId = messageId
        self.sequenceId = sequenceId
        self.timestamp = timestamp
        self.payload = payload
    }
}

public enum WirePayload: Codable, Sendable {
    case ping(PingPayload)
    case pong(PongPayload)
    case hello(DeviceHelloPayload)
    case capabilities(CapabilitiesPayload)
    case notification(NotificationEventPayload)
    case notificationAction(NotificationActionPayload)
    case notificationRemoved(NotificationRemovedPayload)
    case notificationDismissed(NotificationDismissedPayload)
    case iconRequest(IconRequestPayload)
    case iconResponse(IconResponsePayload)
    case clipboard(ClipboardPayload)
    case media(MediaControlPayload)
    case battery(BatteryStatusPayload)
    case fileOffer(FileOfferPayload)
    case fileAck(FileAckPayload)
    case callEvent(CallEventPayload)
    case callAction(CallActionPayload)
    case syncDigest(SyncDigestPayload)
    case unpair(UnpairPayload)
    case error(ErrorPayload)
    case findPhone(FindPhonePayload)
    case openUrl(OpenUrlPayload)
    case pinPrompt(PinPromptPayload)
    case recentPhotosRequest(RecentPhotosRequestPayload)
    case recentPhotosResponse(RecentPhotosResponsePayload)
    case pullPhotoRequest(PullPhotoRequestPayload)
    case deviceControl(DeviceControlPayload)
    case composeSms(ComposeSmsPayload)
    case remoteInput(RemoteInputPayload)
    case screenMirrorRequest(ScreenMirrorRequestPayload)
    case screenMirrorState(ScreenMirrorStatePayload)
    case mirrorInput(MirrorInputPayload)
}

public struct PingPayload: Codable, Sendable {
    public let sentAt: Int64
    public init(sentAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) { self.sentAt = sentAt }
}

public struct PongPayload: Codable, Sendable {
    public let sentAt: Int64
    public init(sentAt: Int64) { self.sentAt = sentAt }
}

public struct DeviceHelloPayload: Codable, Sendable {
    public let deviceId: String
    public let deviceName: String
    public let osVersion: String
    public let appVersion: String
    public let pairingNonce: String
    public let authToken: String

    enum CodingKeys: String, CodingKey {
        case deviceId, deviceName, osVersion, appVersion, pairingNonce, authToken
    }

    public init(
        deviceId: String,
        deviceName: String,
        osVersion: String,
        appVersion: String,
        pairingNonce: String = "",
        authToken: String = ""
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.pairingNonce = pairingNonce
        self.authToken = authToken
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try c.decode(String.self, forKey: .deviceId)
        deviceName = try c.decode(String.self, forKey: .deviceName)
        osVersion = try c.decode(String.self, forKey: .osVersion)
        appVersion = try c.decode(String.self, forKey: .appVersion)
        pairingNonce = try c.decodeIfPresent(String.self, forKey: .pairingNonce) ?? ""
        authToken = try c.decodeIfPresent(String.self, forKey: .authToken) ?? ""
    }
}

public struct CapabilitiesPayload: Codable, Sendable {
    public let protocolVersion: UInt32
    public let supportedFeatures: [String]
    public let authToken: String
    public let hostName: String

    enum CodingKeys: String, CodingKey {
        case protocolVersion, supportedFeatures, authToken, hostName
    }

    public init(
        protocolVersion: UInt32 = 1,
        supportedFeatures: [String],
        authToken: String = "",
        hostName: String = ""
    ) {
        self.protocolVersion = protocolVersion
        self.supportedFeatures = supportedFeatures
        self.authToken = authToken
        self.hostName = hostName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decode(UInt32.self, forKey: .protocolVersion)
        supportedFeatures = try c.decode([String].self, forKey: .supportedFeatures)
        authToken = try c.decodeIfPresent(String.self, forKey: .authToken) ?? ""
        hostName = try c.decodeIfPresent(String.self, forKey: .hostName) ?? ""
    }
}

public struct NotificationActionSpec: Codable, Sendable, Identifiable {
    public var id: String { actionKey }
    public let actionKey: String
    public let title: String
    public let isQuickReply: Bool

    public init(actionKey: String, title: String, isQuickReply: Bool) {
        self.actionKey = actionKey
        self.title = title
        self.isQuickReply = isQuickReply
    }
}

public struct NotificationEventPayload: Codable, Sendable, Identifiable {
    public var id: String { notificationKey }
    public let notificationKey: String
    public let packageName: String
    public let appName: String
    public let iconHash: String
    public let title: String
    public let body: String
    public let isSensitive: Bool
    public let actions: [NotificationActionSpec]
    public let postTime: Int64
    public var sourceDeviceId: String?

    public init(
        notificationKey: String,
        packageName: String,
        appName: String,
        iconHash: String,
        title: String,
        body: String,
        isSensitive: Bool = false,
        actions: [NotificationActionSpec] = [],
        postTime: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        sourceDeviceId: String? = nil
    ) {
        self.notificationKey = notificationKey
        self.packageName = packageName
        self.appName = appName
        self.iconHash = iconHash
        self.title = title
        self.body = body
        self.isSensitive = isSensitive
        self.actions = actions
        self.postTime = postTime
        self.sourceDeviceId = sourceDeviceId
    }
}

public struct NotificationActionPayload: Codable, Sendable {
    public let notificationKey: String
    public let actionKey: String
    public let replyText: String

    public init(notificationKey: String, actionKey: String, replyText: String = "") {
        self.notificationKey = notificationKey
        self.actionKey = actionKey
        self.replyText = replyText
    }
}

public struct NotificationRemovedPayload: Codable, Sendable {
    public let notificationKey: String
    public init(notificationKey: String) { self.notificationKey = notificationKey }
}

public struct NotificationDismissedPayload: Codable, Sendable {
    public let notificationKey: String
    public init(notificationKey: String) { self.notificationKey = notificationKey }
}

public struct IconRequestPayload: Codable, Sendable {
    public let packageName: String
    public let iconHash: String
    public init(packageName: String, iconHash: String) {
        self.packageName = packageName
        self.iconHash = iconHash
    }
}

public struct IconResponsePayload: Codable, Sendable {
    public let packageName: String
    public let iconHash: String
    public let iconPngBase64: String
    public init(packageName: String, iconHash: String, iconPngBase64: String) {
        self.packageName = packageName
        self.iconHash = iconHash
        self.iconPngBase64 = iconPngBase64
    }
}

public struct ClipboardPayload: Codable, Sendable {
    public let text: String
    public let imagePngBase64: String?
    public let contentHash: UInt64

    enum CodingKeys: String, CodingKey {
        case text, imagePngBase64, contentHash
    }

    public init(text: String, imagePngBase64: String? = nil, contentHash: UInt64) {
        self.text = text
        self.imagePngBase64 = imagePngBase64
        self.contentHash = contentHash
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        imagePngBase64 = try c.decodeIfPresent(String.self, forKey: .imagePngBase64)
        if let unsigned = try? c.decode(UInt64.self, forKey: .contentHash) {
            contentHash = unsigned
        } else {
            let signed = try c.decode(Int64.self, forKey: .contentHash)
            contentHash = UInt64(bitPattern: signed)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(imagePngBase64, forKey: .imagePngBase64)
        try c.encode(Int64(bitPattern: contentHash), forKey: .contentHash)
    }
}

public struct MediaControlPayload: Codable, Sendable {
    public enum Command: String, Codable, Sendable {
        case play = "PLAY"
        case pause = "PAUSE"
        case next = "NEXT"
        case previous = "PREVIOUS"
        case seek = "SEEK"
        case state = "STATE"
    }

    public let command: Command
    public let title: String
    public let artist: String
    public let isPlaying: Bool
    public let positionMs: Int64
    public let durationMs: Int64?
    public let artworkBase64: String?

    public init(
        command: Command = .state,
        title: String = "",
        artist: String = "",
        isPlaying: Bool = false,
        positionMs: Int64 = 0,
        durationMs: Int64? = nil,
        artworkBase64: String? = nil
    ) {
        self.command = command
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.artworkBase64 = artworkBase64
    }
}

public struct BatteryStatusPayload: Codable, Sendable {
    public let levelPercent: UInt32
    public let isCharging: Bool
    public let networkType: String

    public init(levelPercent: UInt32, isCharging: Bool, networkType: String) {
        self.levelPercent = levelPercent
        self.isCharging = isCharging
        self.networkType = networkType
    }
}

public struct FileOfferPayload: Codable, Sendable, Identifiable {
    public var id: String { transferId }
    public let transferId: String
    public let fileName: String
    public let mimeType: String
    public let fileSize: UInt64
    public let sha256Hash: String
    public let isClipboardImage: Bool

    public init(
        transferId: String = UUID().uuidString,
        fileName: String,
        mimeType: String = "application/octet-stream",
        fileSize: UInt64,
        sha256Hash: String,
        isClipboardImage: Bool = false
    ) {
        self.transferId = transferId
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.sha256Hash = sha256Hash
        self.isClipboardImage = isClipboardImage
    }
}

public struct FileAckPayload: Codable, Sendable {
    public let transferId: String
    public let accepted: Bool
    public let rejectReason: String

    public init(transferId: String, accepted: Bool, rejectReason: String = "") {
        self.transferId = transferId
        self.accepted = accepted
        self.rejectReason = rejectReason
    }
}

public struct UnpairPayload: Codable, Sendable {
    public let reason: String
    public init(reason: String) { self.reason = reason }
}

public struct ErrorPayload: Codable, Sendable {
    public let code: UInt32
    public let message: String
    public init(code: UInt32, message: String) {
        self.code = code
        self.message = message
    }
}

public struct CallEventPayload: Codable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case ringing = "RINGING"
        case active = "ACTIVE"
        case ended = "ENDED"
    }

    public var id: String { callId }
    public let callId: String
    public let state: State
    public let callerName: String
    public let callerNumber: String
    public let canAnswer: Bool
    public let canDecline: Bool
    public var sourceDeviceId: String?

    public init(
        callId: String,
        state: State,
        callerName: String,
        callerNumber: String = "",
        canAnswer: Bool = true,
        canDecline: Bool = true,
        sourceDeviceId: String? = nil
    ) {
        self.callId = callId
        self.state = state
        self.callerName = callerName
        self.callerNumber = callerNumber
        self.canAnswer = canAnswer
        self.canDecline = canDecline
        self.sourceDeviceId = sourceDeviceId
    }
}

public struct CallActionPayload: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case answer = "ANSWER"
        case decline = "DECLINE"
    }

    public let callId: String
    public let action: Action

    public init(callId: String, action: Action) {
        self.callId = callId
        self.action = action
    }
}

public struct SyncDigestPayload: Codable, Sendable {
    public let activeNotificationKeys: [String]
    public init(activeNotificationKeys: [String]) {
        self.activeNotificationKeys = activeNotificationKeys
    }
}

public struct FindPhonePayload: Codable, Sendable {
    public let durationSeconds: Int
    public init(durationSeconds: Int = 8) {
        self.durationSeconds = durationSeconds
    }
}

public struct OpenUrlPayload: Codable, Sendable {
    public let url: String
    public init(url: String) {
        self.url = url
    }
}

public struct PinPromptPayload: Codable, Sendable {
    public let pinCode: String
    public let hostName: String
    public init(pinCode: String, hostName: String) {
        self.pinCode = pinCode
        self.hostName = hostName
    }
}

public struct RecentPhotosRequestPayload: Codable, Sendable {
    public let limit: Int
    public init(limit: Int = 12) {
        self.limit = limit
    }
}

public struct RecentPhotoItem: Codable, Sendable, Identifiable {
    public let id: String
    public let fileName: String
    public let mimeType: String
    public let fileSize: UInt64
    public let dateTakenMs: Int64
    public let thumbnailBase64: String

    public init(
        id: String,
        fileName: String,
        mimeType: String,
        fileSize: UInt64,
        dateTakenMs: Int64,
        thumbnailBase64: String
    ) {
        self.id = id
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.dateTakenMs = dateTakenMs
        self.thumbnailBase64 = thumbnailBase64
    }
}

public struct RecentPhotosResponsePayload: Codable, Sendable {
    public let photos: [RecentPhotoItem]
    public let permissionRequired: Bool
    public init(photos: [RecentPhotoItem], permissionRequired: Bool = false) {
        self.photos = photos
        self.permissionRequired = permissionRequired
    }
}

public struct PullPhotoRequestPayload: Codable, Sendable {
    public let photoId: String
    public init(photoId: String) {
        self.photoId = photoId
    }
}

public struct DeviceControlPayload: Codable, Sendable {
    public let command: String
    public init(command: String) {
        self.command = command
    }
}

public struct ComposeSmsPayload: Codable, Sendable {
    public let phoneNumber: String
    public let message: String
    public init(phoneNumber: String, message: String) {
        self.phoneNumber = phoneNumber
        self.message = message
    }
}

public struct RemoteInputPayload: Codable, Sendable {
    public let action: String
    public let dx: Double?
    public let dy: Double?
    public init(action: String, dx: Double? = nil, dy: Double? = nil) {
        self.action = action
        self.dx = dx
        self.dy = dy
    }
}

public struct ScreenMirrorRequestPayload: Codable, Sendable {
    public let action: String
    public let maxWidth: Int
    public let fps: Int
    public init(action: String, maxWidth: Int = 540, fps: Int = 15) {
        self.action = action
        self.maxWidth = maxWidth
        self.fps = fps
    }
}

public struct ScreenMirrorStatePayload: Codable, Sendable {
    public let isActive: Bool
    public let width: Int
    public let height: Int
    public let message: String
    public init(isActive: Bool, width: Int = 0, height: Int = 0, message: String = "") {
        self.isActive = isActive
        self.width = width
        self.height = height
        self.message = message
    }
}

public struct MirrorInputPayload: Codable, Sendable {
    public let action: String
    public let x: Double?
    public let y: Double?
    public let x2: Double?
    public let y2: Double?
    public let durationMs: Int?
    public let text: String?

    public init(
        action: String,
        x: Double? = nil,
        y: Double? = nil,
        x2: Double? = nil,
        y2: Double? = nil,
        durationMs: Int? = nil,
        text: String? = nil
    ) {
        self.action = action
        self.x = x
        self.y = y
        self.x2 = x2
        self.y2 = y2
        self.durationMs = durationMs
        self.text = text
    }
}
