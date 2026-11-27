import SwiftUI
import TwoWayCore
import AppKit
import Combine
import UserNotifications
import ServiceManagement
import UniformTypeIdentifiers

@main
struct TwoWayMacApp: App {
    @StateObject private var viewModel = LandingViewModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("TwoWay", id: "main") {
            LandingView(vm: viewModel, server: viewModel.server, notifications: viewModel.server.notificationManager)
                .frame(minWidth: 560, minHeight: 620)
                .onAppear {
                    viewModel.startIfNeeded()
                }
        }
        MenuBarExtra("TwoWay", systemImage: viewModel.server.connectedPhones.isEmpty
                     ? "arrow.left.arrow.right.circle"
                     : "arrow.left.arrow.right.circle.fill") {
            if viewModel.server.connectedPhones.isEmpty {
                Text(viewModel.server.isListening ? "Ready on port \(viewModel.server.boundPort)" : "Offline")
            } else {
                ForEach(Array(viewModel.server.connectedPhones.values)) { phone in
                    let bat = phone.battery.map { " • \($0.levelPercent)%\($0.isCharging ? "⚡" : "")" } ?? ""
                    Text("\(phone.deviceName)\(bat)")
                }
            }
            Divider()
            Button("Open TwoWay Window") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            }
            Button("Send File to Phone...") {
                viewModel.pickAndSendFile()
            }
            .disabled(viewModel.server.connectedPhones.isEmpty)
            Button("Send Mac Clipboard") {
                viewModel.sendCurrentClipboard()
            }
            .disabled(viewModel.server.connectedPhones.isEmpty)
            Button("Ring Phone (Find My Phone)") {
                viewModel.server.sendFindPhone()
            }
            .disabled(viewModel.server.connectedPhones.isEmpty)
            Divider()
            Toggle("Launch at Login", isOn: Binding(
                get: { viewModel.launchAtLogin },
                set: { viewModel.setLaunchAtLogin($0) }
            ))
            if let media = viewModel.server.latestMedia, !media.title.isEmpty {
                Divider()
                Text("\(media.title) — \(media.artist)")
                Button(media.isPlaying ? "Pause Media" : "Play Media") {
                    viewModel.server.sendMediaCommand(media.isPlaying ? .pause : .play)
                }
                Button("Next Track") {
                    viewModel.server.sendMediaCommand(.next)
                }
            }
            Divider()
            Button("Check for Updates...") {
                viewModel.updater.checkForUpdates()
            }
            Button("Quit TwoWay") {
                NSApplication.shared.terminate(nil)
            }
        }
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
    @Published var showPairingQR: Bool = true
    @Published var showLogs: Bool = false
    @Published var copiedURI: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var dropTargetedDeviceId: String? = nil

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
            server.sendOpenURL(text, to: deviceId)
        } else {
            errorMessage = "Copy an http:// or https:// link to your Mac clipboard first."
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
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try server.offerFile(at: url, to: deviceId)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct LandingView: View {
    @ObservedObject var vm: LandingViewModel
    @ObservedObject var server: LocalServer
    @ObservedObject var notifications: MacNotificationManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TwoWay")
                            .font(.title.bold())
                        Text("MacBook ↔ Android")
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
                             : (server.isListening ? "Ready :\(server.boundPort)" : "Offline"))
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.quaternary.opacity(0.6))
                    .clipShape(Capsule())
                }

                if let err = vm.errorMessage {
                    Text(err)
                        .foregroundStyle(.red)
                        .font(.caption)
                }

                // Connected Devices Section (always visible)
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
                                onDropFile: { url in try? server.offerFile(at: url, to: phone.id) },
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

                // Pairing QR Card (shown when disconnected or toggled open)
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

                // Incoming Call HUD
                if let call = vm.server.latestCall {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Incoming Call • \(call.state.rawValue)")
                                .font(.caption.bold())
                            Text("\(call.callerName) \(call.callerNumber)")
                                .font(.subheadline.bold())
                        }
                        Spacer()
                        if call.canDecline {
                            Button("Decline") { vm.server.sendCallAction(callId: call.callId, action: .decline) }
                        }
                        if call.canAnswer {
                            Button("Answer") { vm.server.sendCallAction(callId: call.callId, action: .answer) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(12)
                    .background(.green.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                // Guarded File Confirmation
                ForEach(vm.server.pendingConfirmations) { pending in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Incoming file: \(pending.offer.fileName)")
                                .font(.caption.bold())
                            Text("\(pending.offer.fileSize) bytes • Confirmation required for scripts/archives")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Reject") { vm.server.rejectIncomingFile(transferId: pending.id) }
                        Button("Accept") { vm.server.acceptIncomingFile(transferId: pending.id) }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(10)
                    .background(.orange.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                // Now Playing Media Controls
                if let media = vm.server.latestMedia, !media.title.isEmpty {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(media.title).font(.subheadline.bold())
                            Text(media.artist).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Prev") { vm.server.sendMediaCommand(.previous) }
                        Button(media.isPlaying ? "Pause" : "Play") {
                            vm.server.sendMediaCommand(media.isPlaying ? .pause : .play)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Next") { vm.server.sendMediaCommand(.next) }
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.35))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                // Mirrored Notifications
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Mirrored Notifications")
                            .font(.headline)
                        Spacer()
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
                    if vm.server.notifications.isEmpty {
                        Text("Notifications from your phone will appear here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(vm.server.notifications) { notif in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(notif.appName) • \(notif.title)")
                                        .font(.caption.bold())
                                    Spacer()
                                    Button("Dismiss") {
                                        vm.server.dismissNotification(notificationKey: notif.notificationKey)
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.caption2)
                                }
                                Text(notif.isSensitive ? "[Sensitive notification: Content protected by Android]" : notif.body)
                                    .font(.caption)
                                if let replySpec = notif.actions.first(where: { $0.isQuickReply }) {
                                    HStack {
                                        TextField("Reply...", text: Binding(
                                            get: { vm.replyDrafts[notif.notificationKey] ?? "" },
                                            set: { vm.replyDrafts[notif.notificationKey] = $0 }
                                        ))
                                        .textFieldStyle(.roundedBorder)
                                        Button("Send") {
                                            let text = vm.replyDrafts[notif.notificationKey] ?? ""
                                            vm.server.sendNotificationAction(
                                                NotificationActionPayload(
                                                    notificationKey: notif.notificationKey,
                                                    actionKey: replySpec.actionKey,
                                                    replyText: text
                                                )
                                            )
                                            vm.replyDrafts[notif.notificationKey] = ""
                                        }
                                        .buttonStyle(.borderedProminent)
                                    }
                                }
                            }
                            .padding(10)
                            .background(.quaternary.opacity(0.35))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }

                // Collapsible Activity Logs
                DisclosureGroup("Activity Logs (\(vm.server.logs.count))", isExpanded: $vm.showLogs) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(vm.server.logs, id: \.self) { line in
                            Text(line)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.quaternary.opacity(0.3))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .font(.caption.bold())
            }
            .padding(20)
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
                Button("Send File...", action: onSendFile)
                    .buttonStyle(.borderedProminent)
                Button("Send Clipboard", action: onSyncClipboard)
                    .buttonStyle(.bordered)
                Button("Ring Phone", action: onRingPhone)
                    .buttonStyle(.bordered)
                Button("Open Link", action: onSendLink)
                    .buttonStyle(.bordered)
            }

            Text(isDropTargeted ? "Drop file to send to \(phone.deviceName)" : "Tip: Drag & drop any file here to send wirelessly")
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
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    DispatchQueue.main.async {
                        onDropFile(url)
                    }
                }
            }
            return true
        }
    }
}
