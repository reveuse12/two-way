import SwiftUI
import TwoWayCore
import AppKit
import Combine
import UserNotifications
import ServiceManagement
import UniformTypeIdentifiers

enum MacTab: String, CaseIterable, Identifiable {
    case devices = "Devices"
    case notifications = "Inbox"
    case history = "History"
    case settings = "Settings"
    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .devices: return "macbook.and.iphone"
        case .notifications: return "tray.fill"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
private func makeMenuBarIcon(connected: Bool) -> NSImage {
    let size = NSSize(width: 18, height: 18)
    let img = NSImage(size: size, flipped: false) { _ in
        let leftPath = NSBezierPath(roundedRect: NSRect(x: 2.0, y: 3.5, width: 5.5, height: 11.0), xRadius: 1.8, yRadius: 1.8)
        leftPath.lineWidth = 1.6
        NSColor.black.setStroke()
        leftPath.stroke()

        let rightPath = NSBezierPath(roundedRect: NSRect(x: 10.5, y: 3.5, width: 5.5, height: 11.0), xRadius: 1.8, yRadius: 1.8)
        rightPath.lineWidth = 1.6
        rightPath.stroke()

        let bridge = NSBezierPath(roundedRect: NSRect(x: 6.2, y: 8.1, width: 5.6, height: 1.8), xRadius: 0.9, yRadius: 0.9)
        NSColor.black.setFill()
        bridge.fill()

        if connected {
            let dot = NSBezierPath(ovalIn: NSRect(x: 13.5, y: 13.5, width: 3.5, height: 3.5))
            dot.fill()
        }
        return true
    }
    img.isTemplate = true
    return img
}

private struct TwoWayBrandMark: View {
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.059, green: 0.090, blue: 0.165), Color(red: 0.067, green: 0.133, blue: 0.200)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
            Canvas { ctx, sz in
                let w = sz.width
                let h = sz.height
                let lw = w * 0.065
                let leftRect = CGRect(x: w * 0.23, y: h * 0.27, width: w * 0.22, height: h * 0.46)
                let rightRect = CGRect(x: w * 0.51, y: h * 0.27, width: w * 0.26, height: h * 0.46)
                ctx.stroke(
                    Path(roundedRect: leftRect, cornerRadius: w * 0.06),
                    with: .color(.white.opacity(0.95)),
                    lineWidth: lw
                )
                ctx.stroke(
                    Path(roundedRect: rightRect, cornerRadius: w * 0.06),
                    with: .linearGradient(
                        Gradient(colors: [Color(red: 0.204, green: 0.827, blue: 0.600), Color(red: 0.024, green: 0.714, blue: 0.831)]),
                        startPoint: CGPoint(x: w * 0.5, y: h * 0.25),
                        endPoint: CGPoint(x: w * 0.78, y: h * 0.75)
                    ),
                    lineWidth: lw
                )
                let bridge = CGRect(x: w * 0.37, y: h * 0.46, width: w * 0.25, height: h * 0.08)
                ctx.fill(
                    Path(roundedRect: bridge, cornerRadius: h * 0.04),
                    with: .color(Color(red: 0.204, green: 0.827, blue: 0.600))
                )
            }
        }
        .frame(width: size, height: size)
    }
}

@MainActor
final class TwoWayAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        LandingViewModel.shared?.handleIncomingOpenURLs(urls)
    }

    @objc func sendToPhoneService(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if urls.isEmpty {
            error.pointee = "No files selected to send with TwoWay." as NSString
            return
        }
        LandingViewModel.shared?.handleIncomingOpenURLs(urls)
    }
}

@main
struct TwoWayMacApp: App {
    @NSApplicationDelegateAdaptor(TwoWayAppDelegate.self) private var appDelegate
    @StateObject private var viewModel = LandingViewModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("TwoWay", id: "main") {
            LandingView(vm: viewModel, server: viewModel.server, notifications: viewModel.server.notificationManager)
                .frame(minWidth: 700, minHeight: 580)
                .onAppear {
                    viewModel.startIfNeeded()
                }
        }
        MenuBarExtra {
            MenuBarPopoverView(
                vm: viewModel,
                server: viewModel.server,
                onOpenMainWindow: {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
            )
        } label: {
            Image(nsImage: makeMenuBarIcon(connected: !viewModel.server.connectedPhones.isEmpty))
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class LandingViewModel: ObservableObject {
    weak static var shared: LandingViewModel?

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
    @Published var showSmsComposer: Bool = false
    @Published var smsPhoneNumber: String = ""
    @Published var smsMessage: String = ""

    private let identityStore = IdentityStore()
    private var cancellables = Set<AnyCancellable>()
    private var started = false
    private var pendingOpenURLs: [URL] = []

    init() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
        Self.shared = self
        server.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        updater.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    func handleIncomingOpenURLs(_ urls: [URL]) {
        let fileURLs = urls.filter { $0.isFileURL }
        guard !fileURLs.isEmpty else { return }
        if started && server.isListening {
            dropFiles(fileURLs)
        } else {
            pendingOpenURLs.append(contentsOf: fileURLs)
        }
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
            updater.checkForUpdates()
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
                if !pendingOpenURLs.isEmpty {
                    let queued = pendingOpenURLs
                    pendingOpenURLs.removeAll()
                    dropFiles(queued)
                }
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
            HStack(spacing: 10) {
                TwoWayBrandMark(size: 26)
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

            if let pinReq = server.pendingPinPairing {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(pinReq.deviceName) wants to pair")
                        .font(.caption.bold())
                    HStack {
                        Text(pinReq.pinCode)
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .tracking(2)
                        Spacer()
                        Button("Decline") { server.rejectPendingPinPairing() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Confirm") { server.confirmPendingPinPairing() }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.green.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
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

                HStack(spacing: 6) {
                    Button("Normal") { server.sendDeviceControl("RING_NORMAL") }
                        .buttonStyle(.bordered).controlSize(.mini)
                    Button("Vibrate") { server.sendDeviceControl("RING_VIBRATE") }
                        .buttonStyle(.bordered).controlSize(.mini)
                    Button("Silent") { server.sendDeviceControl("RING_SILENT") }
                        .buttonStyle(.bordered).controlSize(.mini)
                    Button("Vol -") { server.sendDeviceControl("VOL_DOWN") }
                        .buttonStyle(.bordered).controlSize(.mini)
                    Button("Vol +") { server.sendDeviceControl("VOL_UP") }
                        .buttonStyle(.bordered).controlSize(.mini)
                    Button(server.quietModeEnabled ? "Quiet On" : "Quiet") {
                        server.quietModeEnabled.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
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
        HStack(spacing: 0) {
            // Left Translucent Sidebar
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    TwoWayBrandMark(size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("TwoWay")
                            .font(.headline)
                        HStack(spacing: 5) {
                            BreathingStatusDot(
                                color: !server.connectedPhones.isEmpty ? Color.green : (server.isListening ? Color.orange : Color.red),
                                isPulsing: server.connectedPhones.isEmpty && server.isListening
                            )
                            Text(!server.connectedPhones.isEmpty
                                 ? "Connected"
                                 : (server.isListening ? "Searching..." : "Offline"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 6)

                VStack(spacing: 4) {
                    ForEach(MacTab.allCases) { tab in
                        let isSelected = vm.selectedTab == tab
                        Button {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                                vm.selectedTab = tab
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: tab.systemImage)
                                    .font(.caption)
                                    .frame(width: 16)
                                Text(tab.rawValue)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                Spacer()
                                if tab == .notifications && !server.notifications.isEmpty {
                                    Text("\(server.notifications.count)")
                                        .font(.caption2.monospacedDigit())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.green.opacity(0.18))
                                        .foregroundStyle(Color.green)
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(isSelected ? Color.green.opacity(0.14) : Color.clear)
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                if let media = server.latestMedia, !media.title.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("NOW PLAYING")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Circle()
                                .fill(media.isPlaying ? Color.green : Color.secondary)
                                .frame(width: 5, height: 5)
                        }
                        HStack(spacing: 8) {
                            if let b64 = media.artworkBase64,
                               let imgData = Data(base64Encoded: b64),
                               let art = NSImage(data: imgData) {
                                Image(nsImage: art)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 34, height: 34)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(media.title)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                if !media.artist.isEmpty {
                                    Text(media.artist)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        if let dur = media.durationMs, dur > 0 {
                            ProgressView(value: min(1.0, max(0.0, Double(media.positionMs) / Double(dur))))
                                .progressViewStyle(.linear)
                                .tint(.green)
                        }
                        HStack(spacing: 12) {
                            Button { server.sendMediaCommand(.previous) } label: {
                                Image(systemName: "backward.fill").font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            Button { server.sendMediaCommand(media.isPlaying ? .pause : .play) } label: {
                                Image(systemName: media.isPlaying ? "pause.fill" : "play.fill").font(.caption)
                            }
                            .buttonStyle(.borderless)
                            Button { server.sendMediaCommand(.next) } label: {
                                Image(systemName: "forward.fill").font(.caption2)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.top, 2)
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.4))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Button {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        vm.showPairingQR.toggle()
                        if vm.showPairingQR { vm.refreshQR() }
                        vm.selectedTab = .devices
                    }
                } label: {
                    Label(vm.showPairingQR ? "Hide Pair QR" : "Pair Device", systemImage: "qrcode")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(14)
            .frame(width: 192)
            .frame(maxHeight: .infinity)
            .background(.ultraThinMaterial)

            Divider()

            // Main Canvas
            VStack(alignment: .leading, spacing: 14) {
                if let update = vm.updater.availableUpdate {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(Color.green)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("TwoWay v\(update.latestVersion) is available")
                                .font(.subheadline.weight(.semibold))
                            Text("A newer Mac release is ready on GitHub.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Dismiss") { vm.updater.dismissUpdate() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Download .dmg") { NSWorkspace.shared.open(update.downloadURL) }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.small)
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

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
                    .transition(.opacity.combined(with: .move(edge: .top)))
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
                    .animation(.spring(response: 0.36, dampingFraction: 0.84), value: vm.selectedTab)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: server.activeTransfers.count)
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: server.connectedPhones.count)
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: vm.showPairingQR)
        }
    }

    @ViewBuilder
    private var devicesTabBody: some View {
        // Nearby Auto-Pair 6-Digit PIN Confirmation
        if let pinReq = server.pendingPinPairing {
            HStack(spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.title2)
                    .foregroundStyle(Color.green)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(pinReq.deviceName) wants to pair")
                        .font(.subheadline.weight(.semibold))
                    Text("Confirm this 6-digit code matches your Android screen:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(pinReq.pinCode)
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .tracking(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Button("Decline") { server.rejectPendingPinPairing() }
                    .buttonStyle(.bordered)
                Button("Confirm") { server.confirmPendingPinPairing() }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
            }
            .padding(14)
            .background(Color.green.opacity(0.09))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.green.opacity(0.35), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }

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
                VStack(spacing: 14) {
                    RadarPulseHero(icon: "iphone.gen3", color: server.isListening ? Color.green : Color.secondary)
                    VStack(spacing: 4) {
                        Text("Ready for your phone")
                            .font(.headline)
                        Text("Open TwoWay on Android and scan the QR code to pair over Wi-Fi.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if !vm.showPairingQR {
                        Button("Show Pairing QR") {
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                                vm.showPairingQR = true
                                vm.refreshQR()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .padding(.horizontal, 16)
                .background(.quaternary.opacity(0.25))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else if server.connectedPhones.isEmpty {
                HStack(spacing: 14) {
                    RadarPulseHero(icon: "wifi", color: Color.orange, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Looking for your phone...")
                            .font(.subheadline.weight(.semibold))
                        Text("Make sure both devices are on the same Wi-Fi network.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(14)
                .background(.quaternary.opacity(0.25))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                ForEach(server.pairedDevices) { saved in
                    HStack(spacing: 12) {
                        Image(systemName: "iphone.gen3")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(saved.deviceName)
                                .font(.subheadline.weight(.medium))
                            Text("Android \(saved.osVersion) • Paired • Waiting on Wi-Fi")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Forget", role: .destructive) {
                            server.forgetPairedDevice(deviceId: saved.id)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.22))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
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

                // Phone Controls & Quick SMS Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Phone Controls", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button(server.isMirroringActive ? "Stop Mirror" : "Mirror Screen") {
                            if server.isMirroringActive {
                                server.stopScreenMirror()
                            } else {
                                server.startScreenMirror()
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button(vm.showSmsComposer ? "Hide SMS" : "Quick SMS") {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                vm.showSmsComposer.toggle()
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack(spacing: 6) {
                        Button("Ring") { server.sendDeviceControl("RING_NORMAL") }
                            .buttonStyle(.bordered).controlSize(.small)
                        Button("Vibrate") { server.sendDeviceControl("RING_VIBRATE") }
                            .buttonStyle(.bordered).controlSize(.small)
                        Button("Silent") { server.sendDeviceControl("RING_SILENT") }
                            .buttonStyle(.bordered).controlSize(.small)
                        Button("Vol -") { server.sendDeviceControl("VOL_DOWN") }
                            .buttonStyle(.bordered).controlSize(.small)
                        Button("Vol +") { server.sendDeviceControl("VOL_UP") }
                            .buttonStyle(.bordered).controlSize(.small)
                        Spacer()
                        Button("Camera Snap") { server.sendDeviceControl("CAMERA_SNAP") }
                            .buttonStyle(.bordered).controlSize(.small)
                        Button("Screenshot") { server.sendDeviceControl("TAKE_SCREENSHOT") }
                            .buttonStyle(.bordered).controlSize(.small)
                    }

                    if vm.showSmsComposer {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                TextField("Phone number (e.g. +1555...)", text: $vm.smsPhoneNumber)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 190)
                                TextField("Message...", text: $vm.smsMessage)
                                    .textFieldStyle(.roundedBorder)
                                Button("Send SMS") {
                                    server.sendComposeSms(phoneNumber: vm.smsPhoneNumber, message: vm.smsMessage)
                                    vm.smsMessage = ""
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .disabled(vm.smsPhoneNumber.trimmingCharacters(in: .whitespaces).isEmpty || vm.smsMessage.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.24))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                if !server.hasAccessibilityPermission {
                    HStack(spacing: 10) {
                        Image(systemName: "hand.raised.fill")
                            .foregroundStyle(Color.orange)
                        Text("Grant Accessibility access so Android's Mac Remote (slides & trackpad) can control your cursor and keys.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Grant") { server.openAccessibilitySettings() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onAppear { server.refreshAccessibilityPermission() }
                }

                if server.isMirroringActive || server.mirrorFrameData != nil || !server.mirrorStatusText.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Phone Screen Mirror", systemImage: "iphone.radiowaves.left.and.right")
                                .font(.subheadline.weight(.semibold))
                            if !server.mirrorStatusText.isEmpty {
                                Text("• \(server.mirrorStatusText)")
                                    .font(.caption)
                                    .foregroundStyle(server.isMirroringActive ? Color.green : .secondary)
                            }
                            Spacer()
                            Button("Stop") { server.stopScreenMirror() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        if let data = server.mirrorFrameData, let nsImage = NSImage(data: data) {
                            Image(nsImage: nsImage)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: 360)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("Waiting for screen capture approval on your phone...")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 12)
                        }
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.28))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                // Recent Phone Photos Strip
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Recent Phone Photos", systemImage: "photo.on.rectangle.angled")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if server.isLoadingRecentPhotos {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Button {
                            server.requestRecentPhotos(limit: 12)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if server.recentPhotosPermissionRequired {
                        Text("Allow Photo Access on your Android phone in TwoWay to browse recent camera photos here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if server.recentPhotos.isEmpty {
                        Text("Click Refresh to load your phone's latest camera photos. Click any photo to pull it to Downloads/TwoWay.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(server.recentPhotos) { item in
                                    Button {
                                        server.pullRecentPhoto(id: item.id)
                                    } label: {
                                        ZStack(alignment: .bottomTrailing) {
                                            if let data = Data(base64Encoded: item.thumbnailBase64),
                                               let nsImage = NSImage(data: data) {
                                                Image(nsImage: nsImage)
                                                    .resizable()
                                                    .aspectRatio(contentMode: .fill)
                                                    .frame(width: 72, height: 72)
                                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            } else {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(.quaternary)
                                                    .frame(width: 72, height: 72)
                                                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                                            }
                                            Image(systemName: "arrow.down.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.white, Color.black.opacity(0.65))
                                                .padding(4)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .help("Pull \(item.fileName) to Downloads/TwoWay")
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.24))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onAppear {
                    if server.recentPhotos.isEmpty && !server.isLoadingRecentPhotos {
                        server.requestRecentPhotos(limit: 12)
                    }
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
                                        if ok {
                                            server.removeLocalNotification(notificationKey: notif.notificationKey)
                                        } else {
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
            if !server.clipboardHistory.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent Shared Clips")
                        .font(.subheadline.weight(.semibold))
                    ForEach(server.clipboardHistory.prefix(5), id: \.self) { clip in
                        HStack(spacing: 8) {
                            Text(clip)
                                .font(.caption)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(clip, forType: .string)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.quaternary.opacity(0.25))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.bottom, 6)
            }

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
                    let row = HStack(alignment: .top, spacing: 10) {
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
                        if let actionURL = entry.actionURL {
                            Image(systemName: actionURL.isFileURL ? "folder" : "arrow.up.forward.square")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.28))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                    if let actionURL = entry.actionURL {
                        Button {
                            if actionURL.isFileURL {
                                NSWorkspace.shared.activateFileViewerSelecting([actionURL])
                            } else {
                                NSWorkspace.shared.open(actionURL)
                            }
                        } label: {
                            row
                        }
                        .buttonStyle(.plain)
                    } else {
                        row
                    }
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
                Toggle("Phone Battery Alerts (<= 15% & 100%)", isOn: Binding(
                    get: { vm.server.batteryAlertsEnabled },
                    set: { vm.server.batteryAlertsEnabled = $0 }
                ))
                Toggle("Quiet Mode (Mute notification popups)", isOn: Binding(
                    get: { vm.server.quietModeEnabled },
                    set: { vm.server.quietModeEnabled = $0 }
                ))
                HStack {
                    Text("Accessibility (Mac Remote)")
                        .font(.subheadline)
                    Spacer()
                    Text(vm.server.hasAccessibilityPermission ? "Granted" : "Not Granted")
                        .font(.caption)
                        .foregroundStyle(vm.server.hasAccessibilityPermission ? Color.green : Color.orange)
                    if !vm.server.hasAccessibilityPermission {
                        Button("Open Settings") { vm.server.openAccessibilitySettings() }
                            .controlSize(.small)
                    }
                }
                HStack {
                    Text("App Updates")
                        .font(.subheadline)
                    Spacer()
                    if let msg = vm.updater.statusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(vm.updater.isChecking ? "Checking..." : "Check Now") {
                        vm.updater.checkForUpdates(manual: true)
                    }
                    .disabled(vm.updater.isChecking)
                    .controlSize(.small)
                }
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
                let ips = PairingQR.allReachableIPv4s()
                if !ips.isEmpty {
                    Text("• Reachable IPs (Wi-Fi / Hotspot / Tailscale): \(ips.map { "\($0.interface): \($0.ip)" }.joined(separator: ", "))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.green.opacity(0.14))
                    Text(String(phone.deviceName.prefix(2)).uppercased())
                        .font(.caption.bold())
                        .foregroundStyle(Color.green)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(phone.deviceName)
                            .font(.subheadline.bold())
                        HStack(spacing: 4) {
                            BreathingStatusDot(color: .green, isPulsing: true)
                            Text(isSelected ? "Active" : "Connected")
                                .font(.caption2.weight(.medium))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.14))
                        .foregroundStyle(Color.green)
                        .clipShape(Capsule())
                    }
                    HStack(spacing: 8) {
                        Text("Android \(phone.osVersion)")
                        if let bat = phone.battery {
                            Text("• \(bat.levelPercent)%\(bat.isCharging ? " ⚡" : "")")
                            Text("• \(bat.networkType == "wifi" ? "Wi-Fi" : bat.networkType.uppercased())")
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

            // 4-up Bento Quick Actions
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                BentoActionTile(icon: "arrow.up.doc.fill", title: "Send Files", subtitle: "Files & folders", highlighted: true, action: onSendFile)
                BentoActionTile(icon: "doc.on.clipboard", title: "Clipboard", subtitle: "Text & images", highlighted: false, action: onSyncClipboard)
                BentoActionTile(icon: "bell.badge.waveform", title: "Find Phone", subtitle: "Ring 8s", highlighted: false, action: onRingPhone)
                BentoActionTile(icon: "arrow.up.right.square", title: "Open Link", subtitle: "From clipboard", highlighted: false, action: onSendLink)
            }

            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.caption2)
                Text(isDropTargeted ? "Drop files or folders to send to \(phone.deviceName)" : "Drag & drop files or folders here to send wirelessly")
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(isDropTargeted ? Color.green.opacity(0.15) : Color.secondary.opacity(0.06))
            .foregroundStyle(isDropTargeted ? Color.green : .secondary)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(14)
        .background(isDropTargeted ? Color.green.opacity(0.08) : Color.secondary.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isDropTargeted ? Color.green : Color.secondary.opacity(0.16), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedFileProviders(providers) { url in
                Task { @MainActor in onDropFile(url) }
            }
        }
    }
}

private struct BreathingStatusDot: View {
    let color: Color
    let isPulsing: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isPulsing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let wave = isPulsing ? (0.5 + 0.5 * sin(t * 2.8)) : 0.0
            ZStack {
                if isPulsing {
                    Circle()
                        .fill(color.opacity(0.35 * (1.0 - wave)))
                        .frame(width: 6 + 6 * wave, height: 6 + 6 * wave)
                }
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            .frame(width: 12, height: 12)
        }
    }
}

private struct RadarPulseHero: View {
    let icon: String
    let color: Color
    var size: CGFloat = 54

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
            let phase = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2
            ZStack {
                Circle()
                    .stroke(color.opacity(0.35 * (1.0 - phase)), lineWidth: 1.5)
                    .frame(width: size + size * 0.65 * phase, height: size + size * 0.65 * phase)
                Circle()
                    .fill(color.opacity(0.12))
                    .frame(width: size, height: size)
                Image(systemName: icon)
                    .font(.system(size: size * 0.40, weight: .medium))
                    .foregroundStyle(color)
            }
            .frame(width: size * 1.65, height: size * 1.65)
        }
    }
}

private struct BentoActionTile: View {
    let icon: String
    let title: String
    let subtitle: String
    let highlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(highlighted ? Color.green : Color.primary)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(highlighted ? Color.green.opacity(0.10) : Color.secondary.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(highlighted ? Color.green.opacity(0.30) : Color.secondary.opacity(0.14), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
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
