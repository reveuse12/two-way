import Foundation
import Network
@preconcurrency import Security
import CryptoKit
import AppKit
import ApplicationServices
import CoreGraphics
import UniformTypeIdentifiers

public struct PairedDeviceRecord: Codable, Identifiable, Sendable {
    public let id: String
    public var deviceName: String
    public var osVersion: String
    public var lastSeenAt: Date

    public init(id: String, deviceName: String, osVersion: String, lastSeenAt: Date = Date()) {
        self.id = id
        self.deviceName = deviceName
        self.osVersion = osVersion
        self.lastSeenAt = lastSeenAt
    }
}

public struct SyncHistoryEntry: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let category: String
    public let title: String
    public let detail: String
    public let actionURL: URL?

    public init(timestamp: Date = Date(), category: String, title: String, detail: String = "", actionURL: URL? = nil) {
        self.timestamp = timestamp
        self.category = category
        self.title = title
        self.detail = detail
        self.actionURL = actionURL
    }
}

public struct PendingPinPairing: Identifiable, Sendable {
    public let id: String // deviceId
    public let deviceName: String
    public let osVersion: String
    public let pinCode: String
    let connectionId: ObjectIdentifier

    public init(id: String, deviceName: String, osVersion: String, pinCode: String, connectionId: ObjectIdentifier) {
        self.id = id
        self.deviceName = deviceName
        self.osVersion = osVersion
        self.pinCode = pinCode
        self.connectionId = connectionId
    }
}

public struct ConnectedPhone: Identifiable, Sendable {
    public let id: String
    public var deviceName: String
    public var osVersion: String
    public var battery: BatteryStatusPayload?
    public var media: MediaControlPayload?
    public var call: CallEventPayload?

    public init(id: String, deviceName: String, osVersion: String) {
        self.id = id
        self.deviceName = deviceName
        self.osVersion = osVersion
    }
}

public struct FileTransferProgress: Identifiable, Sendable {
    public enum Direction: String, Sendable {
        case sending = "Sending"
        case receiving = "Receiving"
    }

    public let id: String
    public let fileName: String
    public let direction: Direction
    public var bytesTransferred: UInt64
    public let totalBytes: UInt64
    public var statusText: String
    public var isFinished: Bool

    public var progress: Double {
        if totalBytes == 0 {
            return isFinished ? 1.0 : 0.0
        }
        return min(1.0, Double(bytesTransferred) / Double(totalBytes))
    }

    public init(
        id: String,
        fileName: String,
        direction: Direction,
        bytesTransferred: UInt64 = 0,
        totalBytes: UInt64,
        statusText: String,
        isFinished: Bool = false
    ) {
        self.id = id
        self.fileName = fileName
        self.direction = direction
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
        self.statusText = statusText
        self.isFinished = isFinished
    }
}

@MainActor
public final class LocalServer: ObservableObject {
    @Published public private(set) var isListening = false
    @Published public private(set) var boundPort: UInt16 = 0
    @Published public private(set) var connectedClients: Int = 0
    @Published public private(set) var logs: [String] = []
    @Published public private(set) var history: [SyncHistoryEntry] = []
    @Published public private(set) var clipboardHistory: [String] = []
    @Published public private(set) var lastClipboardReceived: String = ""
    @Published public private(set) var notifications: [NotificationEventPayload] = []
    @Published public private(set) var pendingConfirmations: [PendingIncomingTransfer] = []
    @Published public private(set) var activeTransfers: [FileTransferProgress] = []
    @Published public private(set) var lastSavedFileURL: URL?
    @Published public private(set) var pairedDeviceName: String = ""
    @Published public private(set) var latestMedia: MediaControlPayload?
    @Published public private(set) var latestBattery: BatteryStatusPayload?
    @Published public private(set) var latestCall: CallEventPayload?
    @Published public private(set) var connectedPhones: [String: ConnectedPhone] = [:]
    @Published public private(set) var pairedDevices: [PairedDeviceRecord] = []
    @Published public var selectedDeviceId: String?
    @Published public private(set) var pendingPinPairing: PendingPinPairing?
    @Published public private(set) var recentPhotos: [RecentPhotoItem] = []
    @Published public private(set) var recentPhotosPermissionRequired: Bool = false
    @Published public private(set) var isLoadingRecentPhotos: Bool = false
    @Published public var batteryAlertsEnabled: Bool = true {
        didSet { UserDefaults.standard.set(batteryAlertsEnabled, forKey: "twoway.batteryAlertsEnabled") }
    }
    @Published public var quietModeEnabled: Bool = false {
        didSet { UserDefaults.standard.set(quietModeEnabled, forKey: "twoway.quietModeEnabled") }
    }
    @Published public private(set) var hasAccessibilityPermission: Bool = AXIsProcessTrusted()
    @Published public private(set) var isMirroringActive: Bool = false
    @Published public private(set) var mirrorFrameData: Data? = nil
    @Published public private(set) var mirrorStatusText: String = ""
    @Published public private(set) var isRecordingMirror: Bool = false
    @Published public var mirrorQualityPreset: String = "Balanced"
    private var mirrorRecorder: MirrorVideoRecorder?

    public var isQuietModeActive: Bool {
        quietModeEnabled || NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.apple.ScreenSharing"
        }
    }

    public var maxConnectedPhones: Int = 1 // 1 on Free tier, 2 on TwoWay Pro
    public var activePairingSession: PairingSession?
    public let iconCache: IconCache
    public let notificationManager: MacNotificationManager
    public let clipboardWatcher = MacClipboardWatcher()
    public var fileDestinationDir: URL?

    private var listener: NWListener?
    private var serverCertFingerprint: String = ""
    private var lowBatteryAlertSent: Set<String> = []
    private var fullBatteryAlertSent: Set<String> = []
    private var controlConnections: [ObjectIdentifier: NWConnection] = [:]
    private var deviceConnections: [String: NWConnection] = [:]
    private var connectionToDeviceId: [ObjectIdentifier: String] = [:]
    private var notificationToDeviceId: [String: String] = [:]
    private var callToDeviceId: [String: String] = [:]
    private var offerToConnection: [String: NWConnection] = [:]
    private var primaryControlConnection: NWConnection?
    private var lastSequenceIds: [ObjectIdentifier: UInt64] = [:]
    private var outboundSequenceId: UInt64 = 0

    // Incoming file transfers (Android -> Mac)
    private var incomingOffers: [String: FileOfferPayload] = [:]
    private var activeWriters: [String: IncomingFileWriter] = [:]
    private var bulkStreamTransferIds: [ObjectIdentifier: String] = [:]
    private var mirrorConnectionIds: Set<ObjectIdentifier> = []

    // Outgoing file transfers (Mac -> Android)
    private var outgoingFiles: [String: URL] = [:]
    private var temporaryOutgoingFiles: Set<String> = []
    private var bulkConnections: [String: NWConnection] = [:]
    private var cancelledTransfers: Set<String> = []
    private var advertiseBonjourEnabled: Bool = true

    // Authenticated device tokens (deviceId -> 256-bit hex token)
    private static let trustedTokensKey = "com.twoway.trustedDeviceTokens"
    private static let pairedDevicesKey = "com.twoway.pairedDevices"
    private let persistTrustedTokens: Bool
    public var requirePairingAuth: Bool = true
    private var trustedDeviceTokens: [String: String] = [:]

    private let queue = DispatchQueue(label: "com.twoway.localserver")
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(
        iconCache: IconCache = IconCache(),
        notificationManager: MacNotificationManager? = nil,
        persistTrustedTokens: Bool = true
    ) {
        self.iconCache = iconCache
        self.notificationManager = notificationManager ?? MacNotificationManager()
        self.persistTrustedTokens = persistTrustedTokens
        if UserDefaults.standard.object(forKey: "twoway.batteryAlertsEnabled") != nil {
            self.batteryAlertsEnabled = UserDefaults.standard.bool(forKey: "twoway.batteryAlertsEnabled")
        }
        if UserDefaults.standard.object(forKey: "twoway.quietModeEnabled") != nil {
            self.quietModeEnabled = UserDefaults.standard.bool(forKey: "twoway.quietModeEnabled")
        }
        if persistTrustedTokens {
            self.trustedDeviceTokens = Self.loadTrustedTokens()
            self.pairedDevices = Self.loadPairedDevices()
        }
        self.notificationManager.onActionTriggered = { [weak self] action in
            self?.sendNotificationAction(action)
        }
        self.notificationManager.onNotificationDismissed = { [weak self] key in
            self?.dismissNotification(notificationKey: key)
        }
        self.notificationManager.onNotificationViewed = { [weak self] key in
            self?.removeLocalNotification(notificationKey: key)
        }
        self.notificationManager.onCallActionTriggered = { [weak self] callId, action in
            self?.sendCallAction(callId: callId, action: action)
        }
        self.notificationManager.onCallNotificationCleared = { [weak self] callId in
            self?.clearCall(callId: callId)
        }
        self.clipboardWatcher.onTextCopied = { [weak self] text, hash in
            self?.sendClipboardText(text, hash: hash)
        }
        self.clipboardWatcher.onSmallImageCopied = { [weak self] png, hash in
            self?.sendClipboardSmallImage(png, hash: hash)
        }
        self.clipboardWatcher.onLargeImageCopied = { [weak self] png in
            self?.sendClipboardLargeImage(png)
        }
    }

    public func start(identity: SecIdentity, advertiseBonjour: Bool = true, preferredPort: UInt16? = 8899) throws {
        stop()
        serverCertFingerprint = Self.certificateFingerprint(for: identity)
        refreshAccessibilityPermission()
        let dest = fileDestinationDir
        Task.detached(priority: .utility) {
            IncomingFileWriter.pruneStalePartials(olderThanHours: 48, destinationDir: dest)
        }

        let tlsOptions = NWProtocolTLS.Options()
        let secOptions = tlsOptions.securityProtocolOptions
        if let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(secOptions, secIdentity)
        }
        sec_protocol_options_set_min_tls_protocol_version(secOptions, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(secOptions, .TLSv13)

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 16 * 1024 * 1024

        let params = NWParameters(tls: tlsOptions)
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        params.allowLocalEndpointReuse = true

        let targetPort: NWEndpoint.Port = preferredPort.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        let listener = try NWListener(using: params, on: targetPort)
        self.advertiseBonjourEnabled = advertiseBonjour
        if advertiseBonjour {
            listener.service = makeBonjourService()
        }

        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isListening = true
                    self.boundPort = listener.port?.rawValue ?? 0
                    self.appendLog("NWListener ready on port \(self.boundPort) (TLS 1.3 + WebSocket)")
                case .failed(let error):
                    if preferredPort != nil {
                        self.appendLog("Preferred port \(preferredPort!) busy, falling back to dynamic port")
                        try? self.start(identity: identity, advertiseBonjour: advertiseBonjour, preferredPort: nil)
                        return
                    }
                    self.isListening = false
                    self.appendLog("NWListener failed: \(error.localizedDescription)")
                case .cancelled:
                    self.isListening = false
                    self.appendLog("NWListener cancelled")
                default:
                    break
                }
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in
                self?.handleNewConnection(connection)
            }
        }

        listener.start(queue: queue)
        self.listener = listener
    }

    public func stop() {
        for conn in controlConnections.values {
            conn.cancel()
        }
        controlConnections.removeAll()
        deviceConnections.removeAll()
        connectionToDeviceId.removeAll()
        notificationToDeviceId.removeAll()
        callToDeviceId.removeAll()
        offerToConnection.removeAll()
        connectedPhones.removeAll()
        selectedDeviceId = nil
        primaryControlConnection = nil
        lastSequenceIds.removeAll()
        for writer in activeWriters.values {
            writer.abort()
        }
        activeWriters.removeAll()
        incomingOffers.removeAll()
        bulkStreamTransferIds.removeAll()
        outgoingFiles.removeAll()
        pendingConfirmations.removeAll()
        connectedClients = 0
        listener?.cancel()
        listener = nil
        isListening = false
        boundPort = 0
    }

    // MARK: - Public Actions (Mac -> Android)

    private func targetConnection(for deviceId: String?) -> NWConnection? {
        if let deviceId, let conn = deviceConnections[deviceId] {
            return conn
        }
        if let selectedDeviceId, let conn = deviceConnections[selectedDeviceId] {
            return conn
        }
        return primaryControlConnection
    }

    @discardableResult
    public func sendNotificationAction(_ action: NotificationActionPayload, to deviceId: String? = nil) -> Bool {
        let resolvedDevice = deviceId ?? notificationToDeviceId[action.notificationKey]
        guard let conn = targetConnection(for: resolvedDevice) else { return false }
        sendEnvelope(.notificationAction(action), on: conn)
        if !action.replyText.isEmpty {
            recordHistory("notification", "Replied from Mac", action.replyText)
        }
        appendLog("Sent NotificationAction (\(action.actionKey)) for \(action.notificationKey)")
        return true
    }

    public func sendClipboardText(_ text: String, hash: UInt64? = nil) {
        guard !controlConnections.isEmpty else { return }
        let h = hash ?? ClipboardEchoSuppressor.fnv1a64(text)
        for conn in controlConnections.values {
            sendEnvelope(.clipboard(ClipboardPayload(text: text, contentHash: h)), on: conn)
        }
        recordHistory("clipboard", "Clipboard sent to phone", "\(text.count) characters")
        recordClipboardHistory(text)
        appendLog("Sent Mac clipboard (\(text.count) chars) to \(controlConnections.count) device(s)")
    }

    public func sendClipboardSmallImage(_ pngData: Data, hash: UInt64? = nil) {
        guard !controlConnections.isEmpty else { return }
        let h = hash ?? ClipboardEchoSuppressor.fnv1a64(pngData)
        let b64 = pngData.base64EncodedString()
        for conn in controlConnections.values {
            sendEnvelope(.clipboard(ClipboardPayload(text: "", imagePngBase64: b64, contentHash: h)), on: conn)
        }
        appendLog("Sent Mac clipboard image (\(pngData.count) bytes)")
    }

    public func sendClipboardLargeImage(_ pngData: Data, to deviceId: String? = nil) {
        guard let conn = targetConnection(for: deviceId) else { return }
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-clip-\(UUID().uuidString).png")
        do {
            try pngData.write(to: tempURL)
            let sha = SHA256.hash(data: pngData).map { String(format: "%02x", $0) }.joined()
            let offer = FileOfferPayload(
                fileName: "clipboard.png",
                mimeType: "image/png",
                fileSize: UInt64(pngData.count),
                sha256Hash: sha,
                isClipboardImage: true
            )
            outgoingFiles[offer.transferId] = tempURL
            sendEnvelope(.fileOffer(offer), on: conn)
            appendLog("Offered large clipboard image via Bulk Lane (\(pngData.count) bytes)")
        } catch {
            appendLog("Failed to stage clipboard image: \(error.localizedDescription)")
        }
    }

    public func sendMediaCommand(_ command: MediaControlPayload.Command, to deviceId: String? = nil) {
        guard let conn = targetConnection(for: deviceId) else { return }
        sendEnvelope(.media(MediaControlPayload(command: command)), on: conn)
        appendLog("Sent Media command: \(command.rawValue)")
    }

    public func sendFindPhone(durationSeconds: Int = 8, to deviceId: String? = nil) {
        guard let conn = targetConnection(for: deviceId) else { return }
        sendEnvelope(.findPhone(FindPhonePayload(durationSeconds: durationSeconds)), on: conn)
        recordHistory("device", "Rang phone", "Find My Phone (\(durationSeconds)s)")
        appendLog("Sent Find Phone ring command (\(durationSeconds)s)")
    }

    public func sendOpenURL(_ urlString: String, to deviceId: String? = nil) {
        guard let conn = targetConnection(for: deviceId),
              let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return }
        sendEnvelope(.openUrl(OpenUrlPayload(url: url.absoluteString)), on: conn)
        recordHistory("link", "Sent link to phone", url.host ?? url.absoluteString, actionURL: url)
        appendLog("Sent Open URL to Android: \(url.absoluteString)")
    }

    public func sendDeviceControl(_ command: String, to deviceId: String? = nil) {
        guard let conn = targetConnection(for: deviceId) else { return }
        sendEnvelope(.deviceControl(DeviceControlPayload(command: command)), on: conn)
        appendLog("Sent DeviceControl: \(command)")
    }

    public func refreshAccessibilityPermission() {
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public func startScreenMirror(maxWidth: Int = 540, fps: Int = 15, to deviceId: String? = nil) {
        guard let conn = targetConnection(for: deviceId) else { return }
        mirrorStatusText = isMirroringActive ? "Updating quality..." : "Requesting screen capture on phone..."
        sendEnvelope(.screenMirrorRequest(ScreenMirrorRequestPayload(action: "START", maxWidth: maxWidth, fps: fps)), on: conn)
        appendLog("Requested Screen Mirror START (\(maxWidth)px @ \(fps)fps)")
    }

    public func setScreenMirrorPreset(_ preset: String, to deviceId: String? = nil) {
        mirrorQualityPreset = preset
        let (maxWidth, fps): (Int, Int) = {
            switch preset {
            case "Eco": return (420, 12)
            case "HD": return (720, 24)
            default: return (540, 15)
            }
        }()
        if isMirroringActive {
            startScreenMirror(maxWidth: maxWidth, fps: fps, to: deviceId)
        }
    }

    public func startScreenMirrorWithCurrentPreset(to deviceId: String? = nil) {
        let (maxWidth, fps): (Int, Int) = {
            switch mirrorQualityPreset {
            case "Eco": return (420, 12)
            case "HD": return (720, 24)
            default: return (540, 15)
            }
        }()
        startScreenMirror(maxWidth: maxWidth, fps: fps, to: deviceId)
    }

    public func stopScreenMirror(to deviceId: String? = nil) {
        isMirroringActive = false
        mirrorStatusText = ""
        stopMirrorRecording()
        if let conn = targetConnection(for: deviceId) {
            sendEnvelope(.screenMirrorRequest(ScreenMirrorRequestPayload(action: "STOP")), on: conn)
        }
        appendLog("Stopped Screen Mirror")
    }

    public func sendMirrorInput(_ input: MirrorInputPayload, to deviceId: String? = nil) {
        guard let conn = targetConnection(for: deviceId) else { return }
        sendEnvelope(.mirrorInput(input), on: conn)
    }

    @discardableResult
    public func saveMirrorSnapshot() -> URL? {
        guard let data = mirrorFrameData else { return nil }
        let dir = fileDestinationDir ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TwoWay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let outURL = dir.appendingPathComponent("Mirror-\(formatter.string(from: Date())).jpg")
        do {
            try data.write(to: outURL)
            recordHistory("file", "Mirror Snapshot Saved", outURL.lastPathComponent, actionURL: outURL)
            appendLog("Saved Mirror snapshot: \(outURL.lastPathComponent)")
            return outURL
        } catch {
            appendLog("Failed saving Mirror snapshot: \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    public func copyMirrorSnapshot() -> Bool {
        guard let data = mirrorFrameData, let image = NSImage(data: data) else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        appendLog("Copied Mirror snapshot to Mac clipboard")
        return true
    }

    public func startMirrorRecording() {
        guard isMirroringActive, !isRecordingMirror else { return }
        let dir = fileDestinationDir ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TwoWay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let outURL = dir.appendingPathComponent("Mirror-\(formatter.string(from: Date())).mp4")
        let recorder = MirrorVideoRecorder(outputURL: outURL)
        mirrorRecorder = recorder
        isRecordingMirror = true
        if let frame = mirrorFrameData {
            recorder.appendJPEG(frame)
        }
        appendLog("Started Mirror recording -> \(outURL.lastPathComponent)")
    }

    public func stopMirrorRecording() {
        guard let recorder = mirrorRecorder else {
            isRecordingMirror = false
            return
        }
        mirrorRecorder = nil
        isRecordingMirror = false
        recorder.finish { [weak self] url in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let url {
                    self.recordHistory("file", "Mirror Recording Saved", url.lastPathComponent, actionURL: url)
                    self.appendLog("Saved Mirror recording: \(url.lastPathComponent)")
                } else {
                    self.appendLog("Mirror recording finished with no frames")
                }
            }
        }
    }

    public func sendComposeSms(phoneNumber: String, message: String, to deviceId: String? = nil) {
        let num = phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !num.isEmpty, !msg.isEmpty, let conn = targetConnection(for: deviceId) else { return }
        sendEnvelope(.composeSms(ComposeSmsPayload(phoneNumber: num, message: msg)), on: conn)
        recordHistory("notification", "SMS to \(num)", msg)
        appendLog("Sent ComposeSMS to \(num)")
    }

    public func sendCallAction(callId: String, action: CallActionPayload.Action, to deviceId: String? = nil) {
        let resolvedDevice = deviceId ?? callToDeviceId[callId]
        guard let conn = targetConnection(for: resolvedDevice) else { return }
        sendEnvelope(.callAction(CallActionPayload(callId: callId, action: action)), on: conn)
        appendLog("Sent CallAction \(action.rawValue) for \(callId)")
        clearCall(callId: callId, deviceId: resolvedDevice)
    }

    public func clearCall(callId: String, deviceId: String? = nil) {
        let resolvedDevice = deviceId ?? callToDeviceId.removeValue(forKey: callId)
        if let devId = resolvedDevice, var phone = connectedPhones[devId], phone.call?.callId == callId {
            phone.call = nil
            connectedPhones[devId] = phone
        }
        if latestCall?.callId == callId {
            latestCall = nil
        }
        notificationManager.remove(notificationKey: "call-\(callId)")
    }

    public func acceptIncomingFile(transferId: String) {
        pendingConfirmations.removeAll { $0.id == transferId }
        guard let offer = incomingOffers[transferId],
              let conn = offerToConnection[transferId] ?? primaryControlConnection else { return }
        do {
            let writer = try IncomingFileWriter(offer: offer, destinationDir: fileDestinationDir)
            activeWriters[transferId] = writer
            if !offer.isClipboardImage {
                upsertTransfer(FileTransferProgress(
                    id: transferId,
                    fileName: offer.fileName,
                    direction: .receiving,
                    bytesTransferred: 0,
                    totalBytes: offer.fileSize,
                    statusText: "Receiving..."
                ))
            }
            sendEnvelope(.fileAck(FileAckPayload(transferId: transferId, accepted: true)), on: conn)
            appendLog("Accepted file \(offer.fileName) (\(offer.fileSize) bytes)")
        } catch {
            sendEnvelope(.fileAck(FileAckPayload(transferId: transferId, accepted: false, rejectReason: error.localizedDescription)), on: conn)
            appendLog("Failed to prepare writer for \(offer.fileName): \(error.localizedDescription)")
        }
    }

    public func rejectIncomingFile(transferId: String, reason: String = "Rejected by user") {
        pendingConfirmations.removeAll { $0.id == transferId }
        incomingOffers.removeValue(forKey: transferId)
        guard let conn = offerToConnection.removeValue(forKey: transferId) ?? primaryControlConnection else { return }
        sendEnvelope(.fileAck(FileAckPayload(transferId: transferId, accepted: false, rejectReason: reason)), on: conn)
        appendLog("Rejected incoming file \(transferId): \(reason)")
    }

    @discardableResult
    public func offerFile(at url: URL, to deviceId: String? = nil) throws -> FileOfferPayload {
        guard let conn = targetConnection(for: deviceId) else {
            throw NSError(domain: "TwoWay", code: -1, userInfo: [NSLocalizedDescriptionKey: "No connected Android device"])
        }
        var isDir: ObjCBool = false
        var sourceURL = url
        var isTempZip = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-zip-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let zipURL = tempDir.appendingPathComponent("\(url.lastPathComponent).zip")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", url.path, zipURL.path]
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                try? FileManager.default.removeItem(at: tempDir)
                throw NSError(domain: "TwoWay", code: -2, userInfo: [NSLocalizedDescriptionKey: "Failed to archive folder \(url.lastPathComponent)"])
            }
            sourceURL = zipURL
            isTempZip = true
        }
        let (sha, totalBytes) = try Self.streamingSHA256AndSize(of: sourceURL)
        let mime = UTType(filenameExtension: sourceURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let offer = FileOfferPayload(
            fileName: sourceURL.lastPathComponent,
            mimeType: mime,
            fileSize: totalBytes,
            sha256Hash: sha
        )
        outgoingFiles[offer.transferId] = sourceURL
        if isTempZip {
            temporaryOutgoingFiles.insert(offer.transferId)
        }
        upsertTransfer(FileTransferProgress(
            id: offer.transferId,
            fileName: offer.fileName,
            direction: .sending,
            bytesTransferred: 0,
            totalBytes: offer.fileSize,
            statusText: "Waiting for phone..."
        ))
        sendEnvelope(.fileOffer(offer), on: conn)
        appendLog("Offered file \(offer.fileName) (\(offer.fileSize) bytes) id=\(offer.transferId)")
        return offer
    }

    private static func streamingSHA256AndSize(of url: URL) throws -> (String, UInt64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var totalBytes: UInt64 = 0
        while true {
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            totalBytes += UInt64(chunk.count)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, totalBytes)
    }

    private func cleanupTempOutgoingFile(for transferId: String, url: URL?) {
        guard temporaryOutgoingFiles.remove(transferId) != nil, let url else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    public func selectPhone(_ deviceId: String) {
        selectedDeviceId = deviceId
        if let phone = connectedPhones[deviceId] {
            pairedDeviceName = phone.deviceName
            latestBattery = phone.battery
            latestMedia = phone.media
            latestCall = phone.call
        }
    }

    public func disconnectPhone(deviceId: String) {
        guard let conn = deviceConnections[deviceId] else { return }
        conn.cancel()
        appendLog("Disconnected \(connectedPhones[deviceId]?.deviceName ?? deviceId)")
    }

    public func forgetPairedDevice(deviceId: String) {
        trustedDeviceTokens.removeValue(forKey: deviceId)
        saveTrustedTokens()
        if let conn = deviceConnections[deviceId] {
            sendEnvelope(.unpair(UnpairPayload(reason: "Forgotten by Mac")), on: conn)
            conn.cancel()
        }
        pairedDevices.removeAll { $0.id == deviceId }
        savePairedDevices()
        appendLog("Forgot paired device \(deviceId)")
    }

    private func upsertPairedDevice(id: String, name: String, osVersion: String) {
        if let idx = pairedDevices.firstIndex(where: { $0.id == id }) {
            pairedDevices[idx].deviceName = name
            pairedDevices[idx].osVersion = osVersion
            pairedDevices[idx].lastSeenAt = Date()
        } else {
            pairedDevices.insert(PairedDeviceRecord(id: id, deviceName: name, osVersion: osVersion), at: 0)
        }
        savePairedDevices()
    }

    private static func supportFileURL(_ filename: String) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = base.appendingPathComponent("TwoWay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(filename)
    }

    private static func loadTrustedTokens() -> [String: String] {
        if let url = supportFileURL("trusted_tokens.json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            return decoded
        }
        if let legacy = UserDefaults.standard.dictionary(forKey: Self.trustedTokensKey) as? [String: String] {
            return legacy
        }
        return [:]
    }

    private func saveTrustedTokens() {
        guard persistTrustedTokens,
              let url = Self.supportFileURL("trusted_tokens.json"),
              let data = try? JSONEncoder().encode(trustedDeviceTokens) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func loadPairedDevices() -> [PairedDeviceRecord] {
        if let url = supportFileURL("paired_devices.json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([PairedDeviceRecord].self, from: data) {
            return decoded
        }
        if let data = UserDefaults.standard.data(forKey: Self.pairedDevicesKey),
           let decoded = try? JSONDecoder().decode([PairedDeviceRecord].self, from: data) {
            return decoded
        }
        return []
    }

    private func savePairedDevices() {
        guard persistTrustedTokens,
              let url = Self.supportFileURL("paired_devices.json"),
              let data = try? JSONEncoder().encode(pairedDevices) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func certificateFingerprint(for identity: SecIdentity) -> String {
        var certRef: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certRef) == errSecSuccess, let cert = certRef else {
            return ""
        }
        let der = SecCertificateCopyData(cert) as Data
        let digest = SHA256.hash(data: der)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func makeBonjourService() -> NWListener.Service {
        let hostName = Host.current().localizedName ?? "TwoWay Mac"
        var txt = NWTXTRecord(["name": hostName])
        if !serverCertFingerprint.isEmpty {
            txt["fp"] = serverCertFingerprint
        }
        return NWListener.Service(name: hostName, type: "_twoway._tcp", txtRecord: txt)
    }

    public func refreshBonjourAdvertising() {
        guard isListening, advertiseBonjourEnabled, let listener else { return }
        listener.service = makeBonjourService()
        appendLog("Refreshed Bonjour service advertisement")
    }

    public func confirmPendingPinPairing() {
        guard let pending = pendingPinPairing else { return }
        pendingPinPairing = nil
        guard let connection = controlConnections[pending.connectionId] else {
            appendLog("Pending PIN connection closed before confirmation")
            return
        }
        let tokenBytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        let issuedToken = tokenBytes.map { String(format: "%02x", $0) }.joined()
        trustedDeviceTokens[pending.id] = issuedToken
        saveTrustedTokens()
        completeHelloHandshake(
            deviceId: pending.id,
            deviceName: pending.deviceName,
            osVersion: pending.osVersion,
            issuedToken: issuedToken,
            on: connection
        )
    }

    public func rejectPendingPinPairing() {
        guard let pending = pendingPinPairing else { return }
        pendingPinPairing = nil
        if let connection = controlConnections[pending.connectionId] {
            sendEnvelope(.error(ErrorPayload(code: 401, message: "Nearby pairing declined on Mac")), on: connection)
            connection.cancel()
        }
        appendLog("Nearby PIN pairing declined for \(pending.deviceName)")
    }

    public func requestRecentPhotos(limit: Int = 12) {
        guard let conn = targetConnection(for: nil) else { return }
        isLoadingRecentPhotos = true
        sendEnvelope(.recentPhotosRequest(RecentPhotosRequestPayload(limit: limit)), on: conn)
    }

    public func pullRecentPhoto(id: String) {
        guard let conn = targetConnection(for: nil) else { return }
        sendEnvelope(.pullPhotoRequest(PullPhotoRequestPayload(photoId: id)), on: conn)
    }

    public func removeLocalNotification(notificationKey: String) {
        notifications.removeAll { $0.notificationKey == notificationKey }
        notificationManager.remove(notificationKey: notificationKey)
    }

    public func dismissNotification(notificationKey: String) {
        removeLocalNotification(notificationKey: notificationKey)
        let resolvedDevice = notificationToDeviceId[notificationKey]
        if let conn = targetConnection(for: resolvedDevice) {
            sendEnvelope(.notificationDismissed(NotificationDismissedPayload(notificationKey: notificationKey)), on: conn)
        }
    }

    public func cancelTransfer(id: String) {
        cancelledTransfers.insert(id)
        let removedURL = outgoingFiles.removeValue(forKey: id)
        cleanupTempOutgoingFile(for: id, url: removedURL)
        incomingOffers.removeValue(forKey: id)
        activeWriters.removeValue(forKey: id)?.abort()
        if let conn = bulkConnections.removeValue(forKey: id) {
            conn.cancel()
        }
        updateTransferProgress(id: id, statusText: "Cancelled", isFinished: true)
        scheduleTransferRemoval(id: id, delaySeconds: 1.5)
    }

    // MARK: - Connection Lifecycle

    private func handleNewConnection(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        controlConnections[id] = connection
        if primaryControlConnection == nil {
            primaryControlConnection = connection
        }
        connectedClients = controlConnections.count
        appendLog("Incoming connection from \(connection.endpoint)")

        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.appendLog("TLS 1.3 WebSocket handshake succeeded")
                    self.receiveNext(on: connection)
                case .waiting(let err):
                    self.appendLog("Connection waiting: \(err.localizedDescription)")
                case .failed(let err):
                    self.appendLog("Connection failed: \(err.localizedDescription)")
                    self.cleanupConnection(id)
                case .cancelled:
                    self.cleanupConnection(id)
                default:
                    break
                }
            }
        }
        connection.start(queue: queue)
    }

    private func cleanupConnection(_ id: ObjectIdentifier) {
        controlConnections.removeValue(forKey: id)
        lastSequenceIds.removeValue(forKey: id)
        if pendingPinPairing?.connectionId == id {
            pendingPinPairing = nil
        }
        if let devId = connectionToDeviceId.removeValue(forKey: id) {
            if deviceConnections[devId].map(ObjectIdentifier.init) == id {
                deviceConnections.removeValue(forKey: devId)
                connectedPhones.removeValue(forKey: devId)
                if selectedDeviceId == devId {
                    selectedDeviceId = connectedPhones.keys.first
                    if let next = selectedDeviceId {
                        selectPhone(next)
                    } else {
                        pairedDeviceName = ""
                        latestBattery = nil
                        latestMedia = nil
                        latestCall = nil
                    }
                }
            }
        }
        if let transferId = bulkStreamTransferIds.removeValue(forKey: id) {
            activeWriters.removeValue(forKey: transferId)?.abort(keepPartial: true)
            bulkConnections.removeValue(forKey: transferId)
        }
        if mirrorConnectionIds.remove(id) != nil && mirrorConnectionIds.isEmpty {
            isMirroringActive = false
            mirrorStatusText = ""
        }
        if let primary = primaryControlConnection, ObjectIdentifier(primary) == id {
            primaryControlConnection = controlConnections.values.first
        }
        connectedClients = controlConnections.count
    }

    private nonisolated func receiveNext(on connection: NWConnection) {
        connection.receiveMessage { [weak self] content, context, _, error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.appendLog("Receive error: \(error.localizedDescription)")
                    self?.cleanupConnection(ObjectIdentifier(connection))
                }
                return
            }

            let isBinary = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                .flatMap { $0 as? NWProtocolWebSocket.Metadata }?
                .opcode == .binary

            if let data = content, !data.isEmpty {
                Task { @MainActor [weak self] in
                    if isBinary {
                        self?.handleIncomingBinary(data, on: connection)
                    } else if let text = String(data: data, encoding: .utf8) {
                        self?.handleIncomingText(text, data: data, on: connection)
                    }
                }
            }

            if connection.state == .ready {
                self?.receiveNext(on: connection)
            }
        }
    }

    // MARK: - Message Routing

    private func handleIncomingText(_ text: String, data: Data, on connection: NWConnection) {
        // Legacy Phase 0 plain-text spike commands
        if text == "PING" {
            sendText("PONG", on: connection)
            return
        }
        if text.hasPrefix("CLIP:") {
            let clip = String(text.dropFirst(5))
            lastClipboardReceived = clip
            sendText("CLIP_ACK", on: connection)
            return
        }

        // Phase 1 Bulk Lane control frames
        if text.hasPrefix("BULK_INIT:") {
            let transferId = String(text.dropFirst("BULK_INIT:".count))
            guard !cancelledTransfers.contains(transferId), incomingOffers[transferId] != nil else {
                sendText("BULK_ERROR:Unknown transferId", on: connection)
                return
            }
            let connId = ObjectIdentifier(connection)
            // Detach from control count since this is a dedicated bulk socket
            controlConnections.removeValue(forKey: connId)
            if let primary = primaryControlConnection, ObjectIdentifier(primary) == connId {
                primaryControlConnection = controlConnections.values.first
            }
            connectedClients = controlConnections.count
            bulkStreamTransferIds[connId] = transferId
            bulkConnections[transferId] = connection
            let resumeOffset = activeWriters[transferId]?.resumeOffset ?? 0
            if resumeOffset > 0 {
                updateTransferProgress(id: transferId, bytesTransferred: resumeOffset, statusText: "Resuming...")
                sendText("BULK_READY:\(transferId):\(resumeOffset)", on: connection)
                appendLog("Resuming incoming \(transferId) from byte \(resumeOffset)")
            } else {
                sendText("BULK_READY:\(transferId)", on: connection)
            }
            return
        }

        if text.hasPrefix("MIRROR_INIT:") {
            let connId = ObjectIdentifier(connection)
            controlConnections.removeValue(forKey: connId)
            if let primary = primaryControlConnection, ObjectIdentifier(primary) == connId {
                primaryControlConnection = controlConnections.values.first
            }
            connectedClients = controlConnections.count
            mirrorConnectionIds.insert(connId)
            isMirroringActive = true
            mirrorStatusText = "Live"
            sendText("MIRROR_READY", on: connection)
            appendLog("Screen Mirror bulk stream connected")
            return
        }

        if text.hasPrefix("BULK_DONE:") {
            let transferId = String(text.dropFirst("BULK_DONE:".count))
            bulkConnections.removeValue(forKey: transferId)
            finalizeIncomingTransfer(transferId: transferId, on: connection)
            return
        }

        if text.hasPrefix("BULK_PULL:") {
            let transferId = String(text.dropFirst("BULK_PULL:".count))
            guard !cancelledTransfers.contains(transferId), outgoingFiles[transferId] != nil else {
                sendText("BULK_ERROR:Unknown transferId", on: connection)
                return
            }
            let connId = ObjectIdentifier(connection)
            controlConnections.removeValue(forKey: connId)
            if let primary = primaryControlConnection, ObjectIdentifier(primary) == connId {
                primaryControlConnection = controlConnections.values.first
            }
            connectedClients = controlConnections.count
            bulkConnections[transferId] = connection
            streamOutgoingFile(transferId: transferId, on: connection)
            return
        }

        // Typed WireEnvelope JSON
        guard let envelope = try? decoder.decode(WireEnvelope.self, from: data) else {
            appendLog("Received unrecognized frame: \(text.prefix(120))")
            return
        }

        // Replay protection via monotonically increasing session sequenceId
        let connId = ObjectIdentifier(connection)
        if let lastSeq = lastSequenceIds[connId], envelope.sequenceId <= lastSeq {
            appendLog("Replay rejected: seq=\(envelope.sequenceId) <= last=\(lastSeq)")
            sendEnvelope(.error(ErrorPayload(code: 409, message: "Replay sequence rejected")), on: connection)
            return
        }
        lastSequenceIds[connId] = envelope.sequenceId

        routePayload(envelope.payload, on: connection)
    }

    private func routePayload(_ payload: WirePayload, on connection: NWConnection) {
        switch payload {
        case .ping(let ping):
            sendEnvelope(.pong(PongPayload(sentAt: ping.sentAt)), on: connection)

        case .hello(let hello):
            var issuedToken = ""
            if hello.pairingNonce == "NEARBY_PIN" {
                let pin = String(format: "%06d", Int.random(in: 0...999_999))
                let connId = ObjectIdentifier(connection)
                pendingPinPairing = PendingPinPairing(
                    id: hello.deviceId,
                    deviceName: hello.deviceName,
                    osVersion: hello.osVersion,
                    pinCode: pin,
                    connectionId: connId
                )
                let hostName = Host.current().localizedName ?? "TwoWay Mac"
                sendEnvelope(.pinPrompt(PinPromptPayload(pinCode: pin, hostName: hostName)), on: connection)
                appendLog("Nearby 6-digit PIN \(pin) sent for \(hello.deviceName) — awaiting confirmation")
                return
            } else if !hello.pairingNonce.isEmpty {
                guard let session = activePairingSession, session.isNonceValid(hello.pairingNonce) else {
                    sendEnvelope(.error(ErrorPayload(code: 401, message: "Invalid or expired pairing nonce")), on: connection)
                    appendLog("Pairing nonce rejected for \(hello.deviceName)")
                    return
                }
                activePairingSession = nil
                let tokenBytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
                issuedToken = tokenBytes.map { String(format: "%02x", $0) }.joined()
                trustedDeviceTokens[hello.deviceId] = issuedToken
                saveTrustedTokens()
            } else if requirePairingAuth {
                guard let expected = trustedDeviceTokens[hello.deviceId],
                      !expected.isEmpty,
                      hello.authToken == expected else {
                    sendEnvelope(.error(ErrorPayload(code: 401, message: "Authentication required: please re-pair with QR code")), on: connection)
                    appendLog("Unauthenticated reconnect rejected for \(hello.deviceName)")
                    return
                }
                issuedToken = expected
            }
            completeHelloHandshake(
                deviceId: hello.deviceId,
                deviceName: hello.deviceName,
                osVersion: hello.osVersion,
                issuedToken: issuedToken,
                on: connection
            )

        case .notification(let event):
            handleNotificationEvent(event, on: connection)

        case .notificationRemoved(let removed):
            notifications.removeAll { $0.notificationKey == removed.notificationKey }
            notificationManager.remove(notificationKey: removed.notificationKey)
            clearCall(callId: removed.notificationKey)
            appendLog("Notification removed on phone: \(removed.notificationKey)")

        case .iconResponse(let iconResp):
            if let pngData = Data(base64Encoded: iconResp.iconPngBase64) {
                Task {
                    let url = try? await iconCache.store(pngData: pngData, for: iconResp.iconHash)
                    await MainActor.run {
                        self.appendLog("Cached icon for \(iconResp.packageName) (\(pngData.count) bytes)")
                        if let latest = self.notifications.first(where: { $0.iconHash == iconResp.iconHash }) {
                            self.notificationManager.present(latest, iconURL: url)
                        }
                    }
                }
            }

        case .clipboard(let clip):
            if !clip.text.isEmpty {
                lastClipboardReceived = clip.text
                clipboardWatcher.applyInboundText(clip.text, hash: clip.contentHash)
                recordHistory("clipboard", "Clipboard from phone", "\(clip.text.count) characters")
                recordClipboardHistory(clip.text)
                appendLog("Clipboard received (\(clip.text.count) chars)")
            } else if let b64 = clip.imagePngBase64, let png = Data(base64Encoded: b64) {
                clipboardWatcher.applyInboundImage(png)
                recordHistory("clipboard", "Image copied from phone", "\(png.count) bytes")
                appendLog("Clipboard image received (\(png.count) bytes)")
            }

        case .media(let media):
            if let devId = connectionToDeviceId[ObjectIdentifier(connection)], var phone = connectedPhones[devId] {
                phone.media = media
                connectedPhones[devId] = phone
                if selectedDeviceId == nil || selectedDeviceId == devId { latestMedia = media }
            } else {
                latestMedia = media
            }
            appendLog("Now Playing: \(media.title) — \(media.artist) (\(media.isPlaying ? "Playing" : "Paused"))")

        case .battery(let battery):
            let devId = connectionToDeviceId[ObjectIdentifier(connection)] ?? "default"
            var deviceLabel = "Phone"
            if let mappedId = connectionToDeviceId[ObjectIdentifier(connection)], var phone = connectedPhones[mappedId] {
                phone.battery = battery
                connectedPhones[mappedId] = phone
                deviceLabel = phone.deviceName
                if selectedDeviceId == nil || selectedDeviceId == mappedId { latestBattery = battery }
            } else {
                latestBattery = battery
            }
            if batteryAlertsEnabled {
                if battery.levelPercent <= 15 && !battery.isCharging {
                    if !lowBatteryAlertSent.contains(devId) {
                        lowBatteryAlertSent.insert(devId)
                        notificationManager.presentBatteryAlert(
                            title: "\(deviceLabel) Battery Low (\(battery.levelPercent)%)",
                            body: "Plug in your phone soon to keep TwoWay connected.",
                            identifier: "battery-low-\(devId)"
                        )
                    }
                } else if battery.levelPercent > 20 || battery.isCharging {
                    lowBatteryAlertSent.remove(devId)
                }

                if battery.levelPercent >= 100 && battery.isCharging {
                    if !fullBatteryAlertSent.contains(devId) {
                        fullBatteryAlertSent.insert(devId)
                        notificationManager.presentBatteryAlert(
                            title: "\(deviceLabel) Fully Charged (100%)",
                            body: "You can unplug your phone now.",
                            identifier: "battery-full-\(devId)"
                        )
                    }
                } else if battery.levelPercent < 95 || !battery.isCharging {
                    fullBatteryAlertSent.remove(devId)
                }
            }
            appendLog("Battery: \(battery.levelPercent)% \(battery.isCharging ? "⚡" : "") (\(battery.networkType))")

        case .callEvent(let call):
            var stamped = call
            if let devId = connectionToDeviceId[ObjectIdentifier(connection)] {
                stamped.sourceDeviceId = devId
                callToDeviceId[call.callId] = devId
                if var phone = connectedPhones[devId] {
                    phone.call = call.state == .ended ? nil : stamped
                    connectedPhones[devId] = phone
                }
            }
            latestCall = call.state == .ended ? nil : stamped
            if call.state == .ringing {
                notificationManager.presentIncomingCall(stamped)
                recordHistory("call", "Incoming call", "\(call.callerName) \(call.callerNumber)".trimmingCharacters(in: .whitespaces))
            } else {
                notificationManager.remove(notificationKey: "call-\(call.callId)")
            }
            appendLog("Call [\(call.state.rawValue)]: \(call.callerName) \(call.callerNumber)")

        case .syncDigest(let digest):
            let activeSet = Set(digest.activeNotificationKeys)
            let before = notifications.count
            notifications.removeAll { !activeSet.contains($0.notificationKey) }
            if notifications.count != before {
                appendLog("SyncDigest pruned \(before - notifications.count) stale notifications")
            }

        case .notificationDismissed(let dismissed):
            notifications.removeAll { $0.notificationKey == dismissed.notificationKey }
            notificationManager.remove(notificationKey: dismissed.notificationKey)
            appendLog("Notification dismissed on another Mac: \(dismissed.notificationKey)")

        case .fileOffer(let offer):
            incomingOffers[offer.transferId] = offer
            offerToConnection[offer.transferId] = connection
            if FileGuard.requiresExecutableConfirmation(fileName: offer.fileName) {
                pendingConfirmations.append(PendingIncomingTransfer(offer: offer, requiresConfirmation: true))
                appendLog("Guarded file \(offer.fileName) awaiting user confirmation")
            } else {
                acceptIncomingFile(transferId: offer.transferId)
            }

        case .fileAck(let ack):
            if !ack.accepted {
                let removedURL = outgoingFiles.removeValue(forKey: ack.transferId)
                cleanupTempOutgoingFile(for: ack.transferId, url: removedURL)
                updateTransferProgress(
                    id: ack.transferId,
                    statusText: ack.rejectReason.isEmpty ? "Rejected" : ack.rejectReason,
                    isFinished: true
                )
                scheduleTransferRemoval(id: ack.transferId)
                appendLog("Outgoing file \(ack.transferId) rejected: \(ack.rejectReason)")
            } else {
                updateTransferProgress(id: ack.transferId, statusText: "Connecting...")
                appendLog("Outgoing file \(ack.transferId) accepted by Android")
            }

        case .unpair(let unpair):
            appendLog("Peer unpaired: \(unpair.reason)")
            if let devId = connectionToDeviceId[ObjectIdentifier(connection)] {
                trustedDeviceTokens.removeValue(forKey: devId)
                saveTrustedTokens()
            }
            pairedDeviceName = ""
            connection.cancel()

        case .openUrl(let payload):
            if let url = URL(string: payload.url),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
                recordHistory("link", "Opened link from phone", url.host ?? url.absoluteString, actionURL: url)
                appendLog("Opened URL from Android: \(url.absoluteString)")
            }

        case .recentPhotosResponse(let resp):
            isLoadingRecentPhotos = false
            recentPhotosPermissionRequired = resp.permissionRequired
            recentPhotos = resp.photos
            appendLog("Received \(resp.photos.count) recent phone photos (permissionRequired=\(resp.permissionRequired))")

        case .remoteInput(let remote):
            handleRemoteInput(remote)

        case .screenMirrorState(let state):
            isMirroringActive = state.isActive
            mirrorStatusText = state.message
            if !state.isActive {
                mirrorFrameData = nil
                stopMirrorRecording()
            }
            appendLog("Screen Mirror state: active=\(state.isActive) \(state.message)")

        default:
            break
        }
    }

    private func handleRemoteInput(_ remote: RemoteInputPayload) {
        refreshAccessibilityPermission()
        switch remote.action {
        case "LOCK_MAC":
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            proc.arguments = ["displaysleepnow"]
            try? proc.run()
            recordHistory("device", "Locked Mac from phone")
            appendLog("Executed LOCK_MAC from phone")
        case "SLIDE_NEXT":
            postKeyEvent(virtualKey: 124)
        case "SLIDE_PREV":
            postKeyEvent(virtualKey: 123)
        case "SLIDE_START":
            postKeyEvent(virtualKey: 36)
        case "SLIDE_ESC":
            postKeyEvent(virtualKey: 53)
        case "MOUSE_MOVE":
            let dx = remote.dx ?? 0
            let dy = remote.dy ?? 0
            let current = CGEvent(source: nil)?.location ?? .zero
            let next = CGPoint(x: current.x + dx, y: current.y + dy)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: next, mouseButton: .left)?.post(tap: .cghidEventTap)
        case "MOUSE_CLICK":
            let current = CGEvent(source: nil)?.location ?? .zero
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: current, mouseButton: .left)?.post(tap: .cghidEventTap)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: current, mouseButton: .left)?.post(tap: .cghidEventTap)
        default:
            break
        }
    }

    private func postKeyEvent(virtualKey: CGKeyCode) {
        CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: false)?.post(tap: .cghidEventTap)
    }

    private func completeHelloHandshake(
        deviceId: String,
        deviceName: String,
        osVersion: String,
        issuedToken: String,
        on connection: NWConnection
    ) {
        let connId = ObjectIdentifier(connection)
        if connectedPhones[deviceId] == nil && connectedPhones.count >= maxConnectedPhones {
            sendEnvelope(.error(ErrorPayload(
                code: 403,
                message: "Device limit reached (max \(maxConnectedPhones) phone\(maxConnectedPhones == 1 ? "" : "s")). Upgrade to TwoWay Pro for multi-device."
            )), on: connection)
            appendLog("Rejected \(deviceName): max \(maxConnectedPhones) phone(s) reached")
            return
        }
        if let previousConn = deviceConnections[deviceId], ObjectIdentifier(previousConn) != connId {
            connectionToDeviceId.removeValue(forKey: ObjectIdentifier(previousConn))
            previousConn.cancel()
        }
        connectionToDeviceId[connId] = deviceId
        deviceConnections[deviceId] = connection
        let phone = connectedPhones[deviceId] ?? ConnectedPhone(id: deviceId, deviceName: deviceName, osVersion: osVersion)
        connectedPhones[deviceId] = phone
        upsertPairedDevice(id: deviceId, name: deviceName, osVersion: osVersion)
        if selectedDeviceId == nil || selectedDeviceId == deviceId {
            selectPhone(deviceId)
        }
        sendEnvelope(.capabilities(CapabilitiesPayload(
            supportedFeatures: ["notifications", "quick_reply", "file_drop", "clipboard", "recent_photos"],
            authToken: issuedToken,
            hostName: Host.current().localizedName ?? "TwoWay Mac"
        )), on: connection)
        recordHistory("device", "Connected to \(deviceName)", "Android \(osVersion)")
        appendLog("DeviceHello accepted: \(deviceName) (\(osVersion))")
    }

    private func handleNotificationEvent(_ event: NotificationEventPayload, on connection: NWConnection) {
        var stamped = event
        if let devId = connectionToDeviceId[ObjectIdentifier(connection)] {
            stamped.sourceDeviceId = devId
            notificationToDeviceId[event.notificationKey] = devId
        }
        notifications.removeAll { $0.notificationKey == event.notificationKey }
        notifications.insert(stamped, at: 0)
        if notifications.count > 50 {
            notifications.removeLast(notifications.count - 50)
        }
        recordHistory("notification", "\(event.appName) • \(event.title)", event.isSensitive ? "Protected content" : event.body)
        appendLog("Notification [\(event.appName)]: \(event.title)")

        Task {
            let cachedURL = await iconCache.url(for: event.iconHash)
            await MainActor.run {
                if cachedURL == nil && !event.iconHash.isEmpty {
                    self.sendEnvelope(.iconRequest(IconRequestPayload(packageName: event.packageName, iconHash: event.iconHash)), on: connection)
                }
                if !self.isQuietModeActive {
                    self.notificationManager.present(stamped, iconURL: cachedURL)
                }
            }
        }
    }

    private func handleIncomingBinary(_ data: Data, on connection: NWConnection) {
        let connId = ObjectIdentifier(connection)
        if mirrorConnectionIds.contains(connId) {
            if !data.isEmpty && data.count <= 4 * 1024 * 1024 {
                mirrorFrameData = data
                isMirroringActive = true
                mirrorRecorder?.appendJPEG(data)
            }
            return
        }
        guard let transferId = bulkStreamTransferIds[connId],
              let writer = activeWriters[transferId] else {
            return
        }
        do {
            try writer.appendChunk(data)
            updateTransferProgress(
                id: transferId,
                bytesTransferred: UInt64(data.count),
                incremental: true,
                statusText: "Receiving..."
            )
        } catch {
            writer.abort()
            activeWriters.removeValue(forKey: transferId)
            updateTransferProgress(id: transferId, statusText: "Write failed", isFinished: true)
            scheduleTransferRemoval(id: transferId)
            appendLog("Bulk write failed: \(error.localizedDescription)")
        }
    }

    private func finalizeIncomingTransfer(transferId: String, on connection: NWConnection) {
        guard let writer = activeWriters.removeValue(forKey: transferId) else { return }
        incomingOffers.removeValue(forKey: transferId)
        do {
            let savedURL = try writer.finalize()
            if writer.offer.isClipboardImage, let pngData = try? Data(contentsOf: savedURL) {
                clipboardWatcher.applyInboundImage(pngData)
                try? FileManager.default.removeItem(at: savedURL)
                appendLog("Applied bulk clipboard image to Mac pasteboard (\(pngData.count) bytes)")
            } else {
                lastSavedFileURL = savedURL
                updateTransferProgress(
                    id: transferId,
                    bytesTransferred: writer.offer.fileSize,
                    statusText: "Saved",
                    isFinished: true
                )
                scheduleTransferRemoval(id: transferId)
                let devName = connectionToDeviceId[ObjectIdentifier(connection)].flatMap { connectedPhones[$0]?.deviceName }
                notificationManager.presentReceivedFile(at: savedURL, fromDeviceName: devName)
                recordHistory("file", "Received file", savedURL.lastPathComponent, actionURL: savedURL)
                appendLog("Saved & verified file: \(savedURL.lastPathComponent)")
            }
            sendText("BULK_VERIFIED:\(transferId)", on: connection)
        } catch {
            updateTransferProgress(id: transferId, statusText: "Verification failed", isFinished: true)
            scheduleTransferRemoval(id: transferId)
            sendText("BULK_ERROR:\(transferId):\(error.localizedDescription)", on: connection)
            appendLog("File verification failed: \(error.localizedDescription)")
        }
    }

    private func streamOutgoingFile(transferId: String, on connection: NWConnection) {
        guard let url = outgoingFiles.removeValue(forKey: transferId),
              let handle = try? FileHandle(forReadingFrom: url) else {
            updateTransferProgress(id: transferId, statusText: "File not found", isFinished: true)
            scheduleTransferRemoval(id: transferId)
            sendText("BULK_ERROR:\(transferId):File not found", on: connection)
            return
        }

        let totalSize = UInt64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0)
        updateTransferProgress(id: transferId, bytesTransferred: 0, statusText: "Sending...")

        final class StreamState: @unchecked Sendable {
            let handle: FileHandle
            var sentBytes: UInt64 = 0
            var lastReportedBytes: UInt64 = 0
            init(handle: FileHandle) { self.handle = handle }
        }
        let state = StreamState(handle: handle)
        let chunkSize = 64 * 1024

        @Sendable func sendNextChunk() {
            let chunk: Data
            do {
                chunk = try state.handle.read(upToCount: chunkSize) ?? Data()
            } catch {
                try? state.handle.close()
                Task { @MainActor [weak self] in
                    self?.updateTransferProgress(id: transferId, statusText: "Read failed", isFinished: true)
                    self?.scheduleTransferRemoval(id: transferId)
                    self?.sendText("BULK_ERROR:\(transferId):Read error", on: connection)
                }
                return
            }

            if chunk.isEmpty {
                try? state.handle.close()
                Task { @MainActor [weak self] in
                    self?.bulkConnections.removeValue(forKey: transferId)
                    self?.cleanupTempOutgoingFile(for: transferId, url: url)
                    if self?.cancelledTransfers.contains(transferId) == true { return }
                    self?.sendText("BULK_DONE:\(transferId)", on: connection)
                    self?.updateTransferProgress(id: transferId, bytesTransferred: totalSize, statusText: "Sent", isFinished: true)
                    self?.scheduleTransferRemoval(id: transferId)
                    self?.recordHistory("file", "Sent file to phone", url.lastPathComponent)
                    self?.appendLog("Streamed outgoing file \(url.lastPathComponent) (\(totalSize) bytes)")
                }
                return
            }

            let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
            let ctx = NWConnection.ContentContext(identifier: "bulkChunk", metadata: [meta])
            let chunkCount = UInt64(chunk.count)
            connection.send(content: chunk, contentContext: ctx, isComplete: true, completion: .contentProcessed { [weak self] err in
                if let err {
                    try? state.handle.close()
                    Task { @MainActor [weak self] in
                        self?.updateTransferProgress(id: transferId, statusText: "Send failed", isFinished: true)
                        self?.scheduleTransferRemoval(id: transferId)
                        self?.appendLog("Outgoing transfer failed for \(url.lastPathComponent): \(err.localizedDescription)")
                    }
                    return
                }
                state.sentBytes += chunkCount
                if state.sentBytes - state.lastReportedBytes >= 256 * 1024 || state.sentBytes >= totalSize {
                    state.lastReportedBytes = state.sentBytes
                    let sentSnapshot = state.sentBytes
                    Task { @MainActor [weak self] in
                        self?.updateTransferProgress(id: transferId, bytesTransferred: sentSnapshot, statusText: "Sending...")
                    }
                }
                sendNextChunk()
            })
        }

        queue.async {
            sendNextChunk()
        }
    }

    private func upsertTransfer(_ entry: FileTransferProgress) {
        activeTransfers.removeAll { $0.id == entry.id }
        activeTransfers.insert(entry, at: 0)
    }

    private func updateTransferProgress(
        id: String,
        bytesTransferred: UInt64? = nil,
        incremental: Bool = false,
        statusText: String? = nil,
        isFinished: Bool? = nil
    ) {
        guard let idx = activeTransfers.firstIndex(where: { $0.id == id }) else { return }
        if let bytes = bytesTransferred {
            if incremental {
                activeTransfers[idx].bytesTransferred += bytes
            } else {
                activeTransfers[idx].bytesTransferred = bytes
            }
        }
        if let status = statusText {
            activeTransfers[idx].statusText = status
        }
        if let finished = isFinished {
            activeTransfers[idx].isFinished = finished
        }
    }

    private func scheduleTransferRemoval(id: String, delaySeconds: Double = 3.0) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            self?.activeTransfers.removeAll { $0.id == id && $0.isFinished }
        }
    }

    // MARK: - Outbound Helpers

    public func sendEnvelope(_ payload: WirePayload, on connection: NWConnection) {
        outboundSequenceId += 1
        let env = WireEnvelope(sequenceId: outboundSequenceId, payload: payload)
        guard let data = try? encoder.encode(env),
              let text = String(data: data, encoding: .utf8) else { return }
        sendText(text, on: connection)
    }

    public func sendText(_ text: String, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "wsText", metadata: [metadata])
        connection.send(content: text.data(using: .utf8), contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] err in
            if let err {
                Task { @MainActor [weak self] in
                    self?.appendLog("Send error: \(err.localizedDescription)")
                }
            }
        })
    }

    public func clearHistory() {
        history.removeAll()
    }

    private func recordClipboardHistory(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2000 else { return }
        clipboardHistory.removeAll { $0 == trimmed }
        clipboardHistory.insert(trimmed, at: 0)
        if clipboardHistory.count > 10 {
            clipboardHistory.removeLast(clipboardHistory.count - 10)
        }
    }

    private func recordHistory(_ category: String, _ title: String, _ detail: String = "", actionURL: URL? = nil) {
        history.insert(SyncHistoryEntry(category: category, title: title, detail: detail, actionURL: actionURL), at: 0)
        if history.count > 100 {
            history.removeLast(history.count - 100)
        }
    }

    private func appendLog(_ line: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let entry = "[\(ts)] \(line)"
        print(entry)
        fflush(stdout)
        logs.append(entry)
        if logs.count > 100 {
            logs.removeFirst(logs.count - 100)
        }
    }
}
