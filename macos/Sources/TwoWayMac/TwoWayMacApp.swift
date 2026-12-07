import SwiftUI
import TwoWayCore
import AppKit
import Combine
import UserNotifications
import ServiceManagement
import UniformTypeIdentifiers

enum MacTab: String, CaseIterable, Identifiable {
    case devices = "Devices"
    case notifications = "Notifications"
    case history = "History"
    case settings = "Settings"
    var id: String { rawValue }
}

@main
struct TwoWayMacApp: App {
    @StateObject private var viewModel = LandingViewModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("TwoWay", id: "main") {
            LandingView(vm: viewModel, server: viewModel.server, notifications: viewModel.server.notificationManager)
                .frame(minWidth: 580, minHeight: 620)
                .onAppear {
                    viewModel.startIfNeeded()
                }
        }
        MenuBarExtra("TwoWay", systemImage: viewModel.server.connectedPhones.isEmpty
                     ? "arrow.left.arrow.right.circle"
                     : "arrow.left.arrow.right.circle.fill") {
            MenuBarPopoverView(
                vm: viewModel,
                server: viewModel.server,
                onOpenMainWindow: {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
            )
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class LandingViewModel: ObservableObject {
    @Published var server = LocalServer()
    @Published var entitlements = EntitlementManager()
    @Published var updater = UpdaterManager()
    @Published var connectionState = ConnectionStateMachine()
    @Published var fingerprint: String = ""
    @Published var qrImage: NSImage?
    @Published var pairURI: String = ""
    @Published var errorMessage: String?
    @Published var replyDrafts: [String: String] = [:]
    @Published var selectedTab: MacTab = .devices
    @Published var showPairingQR: Bool = false
    @Published var showLogs: Bool = false
    @Published var copiedURI: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var dropTargetedDeviceId: String? = nil
    @Published var isMenuDropTargeted: Bool = false

    private let identityStore = IdentityStore()
    private var cancellables = Set<AnyCancellable>()
    private var started = false

    init() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
        server.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            errorMessage = "Launch at Login: \(error.localizedDescription)"
        }
    }

    func sendClipboardURL(to deviceId: String? = nil) {
        if let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           text.hasPrefix("http://") || text.hasPrefix("https://") {
            errorMessage = nil
            server.sendOpenURL(text, to: deviceId)
        } else {
            errorMessage = "Copy an http:// or https:// link to your Mac clipboard first."
        }
    }

    func dropFile(_ url: URL, to deviceId: String? = nil) {
        dropFiles([url], to: deviceId)
    }

    func dropFiles(_ urls: [URL], to deviceId: String? = nil) {
        errorMessage = nil
        for url in urls {
            do {
                try server.offerFile(at: url, to: deviceId)
            } catch {
                errorMessage = error.localizedDescription
                break
            }
        }
    }

    func clearAllNotifications() {
        for n in server.notifications {
            server.dismissNotification(notificationKey: n.notificationKey)
        }
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        server.maxConnectedPhones = entitlements.isPro ? 2 : 1
        server.notificationManager.requestAuthorization()
        do {
            let identity = try identityStore.loadOrCreateIdentity()
            self.fingerprint = identity.sha256Fingerprint
            try server.start(identity: identity.identity, advertiseBonjour: true)
            server.clipboardWatcher.start()
            connectionState.observeSleepWake { [weak self] in
                self?.server.refreshBonjourAdvertising()
                self?.refreshQR()
            }

            Task {
                for _ in 0..<20 {
                    if server.boundPort > 0 { break }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                refreshQR()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshQR() {
        guard server.boundPort > 0, !fingerprint.isEmpty else { return }
        let ip = PairingQR.localWiFiIPv4() ?? "127.0.0.1"
        let session = PairingSession(ip: ip, port: server.boundPort, fingerprint: fingerprint)
        server.activePairingSession = session
        self.pairURI = session.uri
        print("PAIR_URI: \(session.uri)")
        fflush(stdout)
        if let cg = PairingQR.generateQRImage(from: session.uri, scale: 6.0) {
            self.qrImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
    }

    func copyPairURI() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pairURI, forType: .string)
        copiedURI = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copiedURI = false
        }
    }

    func sendCurrentClipboard() {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            server.sendClipboardText(text)
        }
    }

    func pickAndSendFile(to deviceId: String? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            dropFiles(panel.urls, to: deviceId)
        }
    }
}

private func handleDroppedFileProviders(
    _ providers: [NSItemProvider],
    onFileURL: @escaping @Sendable (URL) -> Void
) -> Bool {
    let urlProviders = providers.filter { $0.canLoadObject(ofClass: URL.self) }
    guard !urlProviders.isEmpty else { return false }
    for provider in urlProviders {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            if let url {
                DispatchQueue.main.async {
                    onFileURL(url)
                }
            }
        }
    }
    return true
}

private struct MenuBarPopoverView: View {
    @ObservedObject var vm: LandingViewModel
    @ObservedObject var server: LocalServer
    let onOpenMainWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("TwoWay")
                        .font(.headline)
                    Text(server.connectedPhones.isEmpty
                         ? (server.isListening ? "LAN Ready • TLS 1.3" : "Offline")
                         : "\(server.connectedPhones.count) device connected")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open App", action: onOpenMainWindow)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            if let phone = server.connectedPhones.values.first {
                HStack(spacing: 10) {
                    Image(systemName: "iphone")
                        .font(.title3)
                        .foregroundStyle(Color.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(phone.deviceName)
                            .font(.subheadline.bold())
                        HStack(spacing: 6) {
                            Text("Android \(phone.osVersion)")
                            if let bat = phone.battery {
                                Text("• \(bat.levelPercent)%\(bat.isCharging ? " ⚡" : "")")
                                Text("• \(bat.networkType.uppercased())")
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .background(Color.green.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 6) {
                    Button("Send Files") { vm.pickAndSendFile() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button("Clipboard") { vm.sendCurrentClipboard() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("Ring") { server.sendFindPhone() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("Link") { vm.sendClipboardURL() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                // Mini Drop Zone
                Text(vm.isMenuDropTargeted ? "Drop files to send!" : "Drag & drop files here to send")
                    .font(.caption2)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(vm.isMenuDropTargeted ? Color.green.opacity(0.15) : Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onDrop(of: [.fileURL], isTargeted: $vm.isMenuDropTargeted) { providers in
                        handleDroppedFileProviders(providers) { url in
                            Task { @MainActor in vm.dropFile(url) }
                        }
                    }

                if !server.activeTransfers.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(server.activeTransfers.prefix(3)) { transfer in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(transfer.fileName)
                                        .font(.caption2.bold())
                                        .lineLimit(1)
                                    Spacer()
                                    Text(transfer.isFinished ? transfer.statusText : "\(Int((transfer.progress * 100).rounded()))%")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    if !transfer.isFinished {
                                        Button {
                                            server.cancelTransfer(id: transfer.id)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                }
                                ProgressView(value: transfer.progress)
                                    .progressViewStyle(.linear)
                            }
                        }
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.3))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            } else {
                Text("No phone connected. Keep TwoWay running on Android to auto-connect on the same Wi-Fi.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let media = server.latestMedia, !media.title.isEmpty {
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(media.title).font(.caption.bold()).lineLimit(1)
                        Text(media.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button(action: { server.sendMediaCommand(.previous) }) {
                        Image(systemName: "backward.fill")
                    }
                    .buttonStyle(.borderless)
                    Button(action: { server.sendMediaCommand(media.isPlaying ? .pause : .play) }) {
                        Image(systemName: media.isPlaying ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.borderless)
                    Button(action: { server.sendMediaCommand(.next) }) {
                        Image(systemName: "forward.fill")
                    }
                    .buttonStyle(.borderless)
                }
            }

            if !server.notifications.isEmpty {
                Divider()
                Text("Recent Notifications")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                ForEach(server.notifications.prefix(3)) { notif in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(notif.appName) • \(notif.title)")
                                .font(.caption2.bold())
                                .lineLimit(1)
                            Text(notif.isSensitive ? "[Sensitive]" : notif.body)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("✕") {
                            server.dismissNotification(notificationKey: notif.notificationKey)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption2)
                    }
                }
            }

            Divider()
            HStack {
                Toggle("Launch at Login", isOn: Binding(
                    get: { vm.launchAtLogin },
                    set: { vm.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 330)
        .onAppear {
            vm.startIfNeeded()
        }
    }
}

struct LandingView: View {
    @ObservedObject var vm: LandingViewModel
    @ObservedObject var server: LocalServer
    @ObservedObject var notifications: MacNotificationManager

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("TwoWay")
                        .font(.title.bold())
                    Text("MacBook ↔ Android • Local TLS 1.3")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                Button(vm.showPairingQR ? "Hide QR" : "Pair Device") {
                    vm.showPairingQR.toggle()
                    if vm.showPairingQR { vm.refreshQR() }
                }
                .buttonStyle(.bordered)

                HStack(spacing: 6) {
                    Circle()
                        .fill(!server.connectedPhones.isEmpty ? Color.green : (server.isListening ? Color.orange : Color.red))
                        .frame(width: 8, height: 8)
                    Text(!server.connectedPhones.isEmpty
                         ? "\(server.connectedPhones.count) Connected"
                         : (server.isListening ? "Ready" : "Offline"))
                        .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.6))
                .clipShape(Capsule())
            }

            // Segmented Tabs
            Picker("Section", selection: $vm.selectedTab) {
                Text("Devices").tag(MacTab.devices)
                Text(server.notifications.isEmpty ? "Notifications" : "Notifications (\(server.notifications.count))")
                    .tag(MacTab.notifications)
                Text(server.history.isEmpty ? "History" : "History (\(server.history.count))")
                    .tag(MacTab.history)
                Text("Settings").tag(MacTab.settings)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let err = vm.errorMessage {
                Text(err)
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            if !server.activeTransfers.isEmpty {
                FileTransfersBanner(
                    transfers: server.activeTransfers,
                    onCancel: { id in server.cancelTransfer(id: id) }
                )
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch vm.selectedTab {
                    case .devices:
                        devicesTabBody
                    case .notifications:
                        notificationsTabBody
                    case .history:
                        historyTabBody
                    case .settings:
                        settingsTabBody
                    }
                }
            }
        }
        .padding(20)
    }

    @ViewBuilder
    private var devicesTabBody: some View {
        // Incoming Call HUD
        if let call = server.latestCall {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Incoming Call • \(call.state.rawValue)")
                        .font(.caption.bold())
                    Text("\(call.callerName) \(call.callerNumber)")
                        .font(.subheadline.bold())
                }
                Spacer()
                if call.canDecline {
                    Button("Decline") { server.sendCallAction(callId: call.callId, action: .decline) }
                }
                if call.canAnswer {
                    Button("Answer") { server.sendCallAction(callId: call.callId, action: .answer) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(12)
            .background(.green.opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }

        // Guarded File Confirmation
        ForEach(server.pendingConfirmations) { pending in
            HStack {
                VStack(alignment: .leading) {
                    Text("Incoming file: \(pending.offer.fileName)")
                        .font(.caption.bold())
                    Text("\(pending.offer.fileSize) bytes • Confirmation required for scripts/archives")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reject") { server.rejectIncomingFile(transferId: pending.id) }
                Button("Accept") { server.acceptIncomingFile(transferId: pending.id) }
                    .buttonStyle(.borderedProminent)
            }
            .padding(10)
            .background(.orange.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }

        // Connected & Previously Paired Devices
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Connected Devices")
                    .font(.headline)
                Spacer()
                Text("\(server.connectedPhones.count)/\(server.maxConnectedPhones)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if server.connectedPhones.isEmpty && server.pairedDevices.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "iphone.slash")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No Android device connected")
                            .font(.subheadline.weight(.medium))
                        Text("Scan the QR code below or paste the Pair URI in TwoWay on Android.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(.quaternary.opacity(0.25))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                ForEach(Array(server.connectedPhones.values)) { phone in
                    ConnectedPhoneCard(
                        phone: phone,
                        isSelected: server.selectedDeviceId == phone.id,
                        onSelect: { server.selectPhone(phone.id) },
                        onSendFile: { vm.pickAndSendFile(to: phone.id) },
                        onDropFile: { url in vm.dropFile(url, to: phone.id) },
                        onSyncClipboard: { vm.sendCurrentClipboard() },
                        onRingPhone: { server.sendFindPhone(to: phone.id) },
                        onSendLink: { vm.sendClipboardURL(to: phone.id) },
                        onDisconnect: { server.disconnectPhone(deviceId: phone.id) },
                        isDropTargeted: Binding(
                            get: { vm.dropTargetedDeviceId == phone.id },
                            set: { vm.dropTargetedDeviceId = $0 ? phone.id : nil }
                        )
                    )
                }

                let offlinePaired = server.pairedDevices.filter { server.connectedPhones[$0.id] == nil }
                if !offlinePaired.isEmpty {
                    Text("Previously Paired (Auto-connects on same Wi-Fi)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    ForEach(offlinePaired) { saved in
                        HStack(spacing: 12) {
                            Image(systemName: "iphone.gen3")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(saved.deviceName)
                                    .font(.subheadline.weight(.medium))
                                Text("Android \(saved.osVersion) • Offline • Waiting on Wi-Fi")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Forget") {
                                server.forgetPairedDevice(deviceId: saved.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(.quaternary.opacity(0.22))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }

        // Now Playing Media Controls
        if let media = server.latestMedia, !media.title.isEmpty {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(media.title).font(.subheadline.bold())
                    Text(media.artist).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Prev") { server.sendMediaCommand(.previous) }
                Button(media.isPlaying ? "Pause" : "Play") {
                    server.sendMediaCommand(media.isPlaying ? .pause : .play)
                }
                .buttonStyle(.borderedProminent)
                Button("Next") { server.sendMediaCommand(.next) }
            }
            .padding(12)
            .background(.quaternary.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }

        // Pairing QR Card
        if server.connectedPhones.isEmpty || vm.showPairingQR {
            HStack(alignment: .top, spacing: 18) {
                Group {
                    if let qr = vm.qrImage {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 140, height: 140)
                            .background(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(.quaternary)
                            .frame(width: 140, height: 140)
                            .overlay(ProgressView())
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Pair an Android Phone")
                        .font(.headline)
                    Text("Open TwoWay on Android and tap \"Scan Mac QR Code\" on the same Wi-Fi.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Local IP: \(PairingQR.localWiFiIPv4() ?? "Unavailable") • Port \(server.boundPort)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    HStack {
                        Button("Refresh QR") { vm.refreshQR() }
                        Button(vm.copiedURI ? "Copied!" : "Copy Pair URI") { vm.copyPairURI() }
                            .disabled(vm.pairURI.isEmpty)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    private var notificationsTabBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mirrored Notifications")
                    .font(.headline)
                Spacer()
                if !server.notifications.isEmpty {
                    Button("Clear All") {
                        vm.clearAllNotifications()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("Test Banner") {
                    notifications.sendTestNotification()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if notifications.authorizationStatus == .denied {
                HStack {
                    Text("macOS notifications are disabled for TwoWay. Enable them in System Settings to see Apple-style banners.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Open Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else if notifications.authorizationStatus == .notDetermined {
                HStack {
                    Text("Allow macOS notifications so Android alerts pop up like native Apple banners.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Allow Notifications") {
                        notifications.requestAuthorization()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(10)
                .background(.quaternary.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            if let err = notifications.lastDeliveryError {
                Text("Notification error: \(err)")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            if server.notifications.isEmpty {
                Text("Notifications from your phone will appear here and as native macOS banners.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(server.notifications) { notif in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("\(notif.appName) • \(notif.title)")
                                .font(.caption.bold())
                            Spacer()
                            Button("Dismiss") {
                                server.dismissNotification(notificationKey: notif.notificationKey)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption2)
                        }
                        Text(notif.isSensitive ? "[Sensitive notification: Content protected by Android]" : notif.body)
                            .font(.caption)
                        let buttonActions = notif.actions.filter { !$0.isQuickReply }
                        if !buttonActions.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(buttonActions) { actionSpec in
                                    Button(actionSpec.title) {
                                        let ok = server.sendNotificationAction(
                                            NotificationActionPayload(
                                                notificationKey: notif.notificationKey,
                                                actionKey: actionSpec.actionKey,
                                                replyText: ""
                                            )
                                        )
                                        if !ok {
                                            vm.errorMessage = "Phone is not connected — could not trigger action."
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                        if let replySpec = notif.actions.first(where: { $0.isQuickReply }) {
                            let draftBinding = Binding(
                                get: { vm.replyDrafts[notif.notificationKey] ?? "" },
                                set: { vm.replyDrafts[notif.notificationKey] = $0 }
                            )
                            let trimmedReply = (vm.replyDrafts[notif.notificationKey] ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            let submitReply: () -> Void = {
                                guard !trimmedReply.isEmpty else { return }
                                let ok = server.sendNotificationAction(
                                    NotificationActionPayload(
                                        notificationKey: notif.notificationKey,
                                        actionKey: replySpec.actionKey,
                                        replyText: trimmedReply
                                    )
                                )
                                if ok {
                                    vm.errorMessage = nil
                                    vm.replyDrafts[notif.notificationKey] = ""
                                    server.removeLocalNotification(notificationKey: notif.notificationKey)
                                } else {
                                    vm.errorMessage = "Phone is not connected — could not send reply."
                                }
                            }
                            HStack {
                                TextField("Reply...", text: draftBinding)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit(submitReply)
                                Button("Send", action: submitReply)
                                    .buttonStyle(.borderedProminent)
                                    .disabled(trimmedReply.isEmpty)
                            }
                        }
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.35))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    @ViewBuilder
    private var historyTabBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Sync History")
                    .font(.headline)
                Spacer()
                if !server.history.isEmpty {
                    Button("Clear") {
                        server.clearHistory()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if server.history.isEmpty {
                Text("No sync history yet. Notifications, clipboard copies, files, calls, and links will appear here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(server.history) { entry in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: historyIcon(for: entry.category))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title)
                                .font(.subheadline.weight(.medium))
                            if !entry.detail.isEmpty {
                                Text(entry.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.28))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private func historyIcon(for category: String) -> String {
        switch category {
        case "device": return "iphone.and.arrow.forward"
        case "notification": return "bell"
        case "clipboard": return "doc.on.clipboard"
        case "file": return "doc"
        case "link": return "link"
        case "call": return "phone"
        default: return "arrow.left.arrow.right"
        }
    }

    @ViewBuilder
    private var settingsTabBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("General")
                    .font(.headline)
                Toggle("Launch TwoWay at Login", isOn: Binding(
                    get: { vm.launchAtLogin },
                    set: { vm.setLaunchAtLogin($0) }
                ))
                HStack {
                    Text("Incoming Files Folder")
                        .font(.subheadline)
                    Spacer()
                    Text("~/Downloads/TwoWay")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Button("Open") {
                        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
                            .appendingPathComponent("TwoWay", isDirectory: true)
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(dir)
                    }
                    .controlSize(.small)
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.28))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 6) {
                Text("Security & Network")
                    .font(.headline)
                Text("• Transport: Pinned TLS 1.3 + WebSocket on port \(server.boundPort)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("• Auto-Discovery: Bonjour (_twoway._tcp) + per-device 256-bit authToken")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("• Identity SHA-256: \(vm.fingerprint.prefix(24))...")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.28))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

private struct ConnectedPhoneCard: View {
    let phone: ConnectedPhone
    let isSelected: Bool
    let onSelect: () -> Void
    let onSendFile: () -> Void
    let onDropFile: (URL) -> Void
    let onSyncClipboard: () -> Void
    let onRingPhone: () -> Void
    let onSendLink: () -> Void
    let onDisconnect: () -> Void
    @Binding var isDropTargeted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "iphone")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(phone.deviceName)
                            .font(.subheadline.bold())
                        if isSelected {
                            Text("Active")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.18))
                                .foregroundStyle(Color.green)
                                .clipShape(Capsule())
                        }
                    }
                    HStack(spacing: 8) {
                        Text("Android \(phone.osVersion)")
                        if let bat = phone.battery {
                            Text("• \(bat.levelPercent)%\(bat.isCharging ? " ⚡" : "")")
                            Text("• \(bat.networkType.uppercased())")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if !isSelected {
                    Button("Select", action: onSelect)
                        .buttonStyle(.bordered)
                }
                Button("Disconnect", role: .destructive, action: onDisconnect)
                    .buttonStyle(.bordered)
            }

            HStack(spacing: 8) {
                Button("Send Files...", action: onSendFile)
                    .buttonStyle(.borderedProminent)
                Button("Send Clipboard", action: onSyncClipboard)
                    .buttonStyle(.bordered)
                Button("Ring Phone", action: onRingPhone)
                    .buttonStyle(.bordered)
                Button("Open Link", action: onSendLink)
                    .buttonStyle(.bordered)
            }

            Text(isDropTargeted ? "Drop files to send to \(phone.deviceName)" : "Tip: Drag & drop files here to send wirelessly")
                .font(.caption2)
                .foregroundStyle(isDropTargeted ? Color.green : .secondary)
        }
        .padding(12)
        .background(isDropTargeted ? Color.green.opacity(0.10) : Color.secondary.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isDropTargeted ? Color.green : Color.clear, lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedFileProviders(providers) { url in
                Task { @MainActor in onDropFile(url) }
            }
        }
    }
}

private struct FileTransfersBanner: View {
    let transfers: [FileTransferProgress]
    let onCancel: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("File Transfers")
                    .font(.caption.bold())
                Spacer()
                Text("\(transfers.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ForEach(transfers) { transfer in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: transfer.direction == .sending ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                            .foregroundStyle(transfer.isFinished ? Color.green : Color.accentColor)
                            .font(.caption)
                        Text(transfer.fileName)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Text(transferSummary(transfer))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if !transfer.isFinished {
                            Button {
                                onCancel(transfer.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Cancel transfer")
                        }
                    }
                    ProgressView(value: transfer.progress)
                        .progressViewStyle(.linear)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func transferSummary(_ transfer: FileTransferProgress) -> String {
        let sent = ByteCountFormatter.string(fromByteCount: Int64(transfer.bytesTransferred), countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: Int64(transfer.totalBytes), countStyle: .file)
        let pct = Int((transfer.progress * 100).rounded())
        if transfer.isFinished {
            return "\(transfer.statusText) • \(total)"
        }
        return "\(transfer.statusText) \(pct)% (\(sent) / \(total))"
    }
}
