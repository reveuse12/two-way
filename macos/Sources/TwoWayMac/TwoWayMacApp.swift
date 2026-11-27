import SwiftUI
import TwoWayCore
import AppKit

@main
struct TwoWayMacApp: App {
    @StateObject private var viewModel = LandingViewModel()

    var body: some Scene {
        WindowGroup("TwoWay — Phase 1") {
            LandingView(vm: viewModel)
                .frame(minWidth: 580, minHeight: 660)
                .onAppear {
                    viewModel.startIfNeeded()
                }
        }
        MenuBarExtra("TwoWay", systemImage: viewModel.server.isListening ? "arrow.left.arrow.right.circle.fill" : "arrow.left.arrow.right.circle") {
            Text(viewModel.server.isListening ? "Listening on port \(viewModel.server.boundPort)" : "Stopped")
            Text("Connected clients: \(viewModel.server.connectedClients)")
            if !viewModel.server.pairedDeviceName.isEmpty {
                Text("Paired: \(viewModel.server.pairedDeviceName)")
            }
            if let bat = viewModel.server.latestBattery {
                Text("Battery: \(bat.levelPercent)% \(bat.isCharging ? "⚡" : "") (\(bat.networkType.uppercased()))")
            }
            if let media = viewModel.server.latestMedia, !media.title.isEmpty {
                Divider()
                Text("\(media.title) — \(media.artist)")
                Button(media.isPlaying ? "Pause" : "Play") {
                    viewModel.server.sendMediaCommand(media.isPlaying ? .pause : .play)
                }
                Button("Next Track") {
                    viewModel.server.sendMediaCommand(.next)
                }
            }
            Divider()
            Button("Send File to Phone...") {
                viewModel.pickAndSendFile()
            }
            .disabled(viewModel.server.connectedClients == 0)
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

    private let identityStore = IdentityStore()
    private var started = false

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
    }

    func pickAndSendFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try server.offerFile(at: url)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct LandingView: View {
    @ObservedObject var vm: LandingViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("TwoWay")
                        .font(.title.bold())
                    Text("MacBook ↔ Android")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.server.connectedClients > 0 ? Color.green : (vm.server.isListening ? Color.orange : Color.red))
                        .frame(width: 8, height: 8)
                    Text(vm.server.connectedClients > 0
                         ? "Connected (\(vm.server.pairedDeviceName.isEmpty ? "Phone" : vm.server.pairedDeviceName))"
                         : (vm.server.isListening ? "Ready :\(vm.server.boundPort)" : "Offline"))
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

            HStack(alignment: .top, spacing: 20) {
                Group {
                    if let qr = vm.qrImage {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 150, height: 150)
                            .background(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(.quaternary)
                            .frame(width: 150, height: 150)
                            .overlay(ProgressView())
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Local IP: \(PairingQR.localWiFiIPv4() ?? "Unavailable")")
                    Text("Connected: \(vm.server.connectedClients) \(vm.server.pairedDeviceName.isEmpty ? "" : "(\(vm.server.pairedDeviceName))")")
                    if vm.server.connectedPhones.count > 1 {
                        HStack(spacing: 6) {
                            ForEach(Array(vm.server.connectedPhones.values)) { phone in
                                Button(phone.deviceName) {
                                    vm.server.selectPhone(phone.id)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    if let bat = vm.server.latestBattery {
                        Text("Phone Battery: \(bat.levelPercent)% \(bat.isCharging ? "⚡" : "") • \(bat.networkType.uppercased())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("ECDSA P-256 SHA-256:")
                        .font(.caption.bold())
                    Text(vm.fingerprint.isEmpty ? "Generating..." : vm.fingerprint)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)

                    HStack {
                        Button("Refresh QR") { vm.refreshQR() }
                        Button("Copy Pair URI") { vm.copyPairURI() }
                            .disabled(vm.pairURI.isEmpty)
                        Button("Send File...") { vm.pickAndSendFile() }
                            .disabled(vm.server.connectedClients == 0)
                    }
                    .padding(.top, 4)
                }
            }

            ForEach(vm.server.pendingConfirmations) { pending in
                HStack {
                    VStack(alignment: .leading) {
                        Text("Incoming guarded file: \(pending.offer.fileName)")
                            .font(.caption.bold())
                        Text("\(pending.offer.fileSize) bytes • Executable/archive confirmation required")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reject") { vm.server.rejectIncomingFile(transferId: pending.id) }
                    Button("Accept") { vm.server.acceptIncomingFile(transferId: pending.id) }
                        .buttonStyle(.borderedProminent)
                }
                .padding(8)
                .background(.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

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
                .padding(10)
                .background(.green.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if let media = vm.server.latestMedia, !media.title.isEmpty {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(media.title).font(.caption.bold())
                        Text(media.artist).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Prev") { vm.server.sendMediaCommand(.previous) }
                    Button(media.isPlaying ? "Pause" : "Play") {
                        vm.server.sendMediaCommand(media.isPlaying ? .pause : .play)
                    }
                    Button("Next") { vm.server.sendMediaCommand(.next) }
                }
                .padding(8)
                .background(.quaternary.opacity(0.4))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if !vm.server.notifications.isEmpty {
                Text("Mirrored Notifications")
                    .font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(vm.server.notifications) { notif in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(notif.appName) • \(notif.title)")
                                    .font(.caption.bold())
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
                                    }
                                }
                            }
                            .padding(8)
                            .background(.quaternary.opacity(0.4))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxHeight: 150)
            }

            Text("Logs")
                .font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(vm.server.logs, id: \.self) { line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(8)
            .background(.quaternary.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(20)
    }
}
