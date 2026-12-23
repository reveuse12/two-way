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
                .frame(minWidth: 780, minHeight: 620)
                .onAppear {
                    viewModel.startIfNeeded()
                }
        }
        .windowStyle(.hiddenTitleBar)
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
                TwoWayBrandMark(size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TwoWay")
                        .font(.system(size: 13.5, weight: .semibold))
                    HStack(spacing: 5) {
                        BreathingStatusDot(
                            color: !server.connectedPhones.isEmpty ? TWTheme.emerald : (server.isListening ? .orange : .red),
                            isPulsing: server.connectedPhones.isEmpty && server.isListening
                        )
                        Text(server.connectedPhones.isEmpty
                             ? (server.isListening ? "LAN Ready • TLS 1.3" : "Offline")
                             : "\(server.connectedPhones.count) device connected")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                ControlPillButton(icon: "macwindow", title: "Open", compact: true, action: onOpenMainWindow)
            }

            if let pinReq = server.pendingPinPairing {
                GlassCard(cornerRadius: 11, padding: 10, highlighted: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("\(pinReq.deviceName) wants to pair", systemImage: "lock.shield.fill")
                            .font(.caption.bold())
                            .foregroundStyle(TWTheme.emerald)
                        HStack {
                            Text(pinReq.pinCode)
                                .font(.system(size: 17, weight: .bold, design: .monospaced))
                                .tracking(2)
                            Spacer()
                            Button("Decline") { server.rejectPendingPinPairing() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("Confirm") { server.confirmPendingPinPairing() }
                                .buttonStyle(.borderedProminent)
                                .tint(TWTheme.emerald)
                                .controlSize(.small)
                        }
                    }
                }
            }

            if let phone = server.connectedPhones.values.first {
                GlassCard(cornerRadius: 11, padding: 10, highlighted: true) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(TWTheme.accentGradient)
                            Image(systemName: "iphone.gen3")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: 32, height: 32)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(phone.deviceName)
                                .font(.subheadline.weight(.semibold))
                            Text("Android \(phone.osVersion)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let bat = phone.battery {
                            HStack(spacing: 4) {
                                StatusBadgePill(
                                    icon: bat.isCharging ? "bolt.fill" : "battery.75",
                                    text: "\(bat.levelPercent)%",
                                    tint: bat.levelPercent <= 20 ? .orange : TWTheme.emerald
                                )
                                StatusBadgePill(
                                    icon: bat.networkType == "wifi" ? "wifi" : "antenna.radiowaves.left.and.right",
                                    text: bat.networkType == "wifi" ? "Wi-Fi" : bat.networkType.uppercased(),
                                    tint: .secondary
                                )
                            }
                        }
                    }
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    PopoverTileButton(icon: "arrow.up.doc.fill", title: "Send", highlighted: true) { vm.pickAndSendFile() }
                    PopoverTileButton(icon: "doc.on.clipboard", title: "Clip") { vm.sendCurrentClipboard() }
                    PopoverTileButton(icon: "bell.badge.waveform", title: "Ring") { server.sendFindPhone() }
                    PopoverTileButton(icon: "link", title: "Link") { vm.sendClipboardURL() }
                }

                HStack(spacing: 8) {
                    SegmentedCapsuleBar(
                        items: [
                            CapsuleSegmentItem(id: "ring", icon: "bell.fill", label: nil, helpText: "Ring Mode: Normal") {
                                server.sendDeviceControl("RING_NORMAL")
                            },
                            CapsuleSegmentItem(id: "vibrate", icon: "iphone.radiowaves.left.and.right", label: nil, helpText: "Ring Mode: Vibrate") {
                                server.sendDeviceControl("RING_VIBRATE")
                            },
                            CapsuleSegmentItem(id: "silent", icon: "bell.slash.fill", label: nil, helpText: "Ring Mode: Silent") {
                                server.sendDeviceControl("RING_SILENT")
                            }
                        ],
                        compact: true
                    )

                    SegmentedCapsuleBar(
                        items: [
                            CapsuleSegmentItem(id: "vdown", icon: "speaker.minus.fill", label: nil, helpText: "Volume Down") {
                                server.sendDeviceControl("VOL_DOWN")
                            },
                            CapsuleSegmentItem(id: "vup", icon: "speaker.plus.fill", label: nil, helpText: "Volume Up") {
                                server.sendDeviceControl("VOL_UP")
                            }
                        ],
                        compact: true
                    )

                    Spacer()

                    ControlPillButton(
                        icon: server.quietModeEnabled ? "moon.fill" : "moon",
                        title: "Quiet",
                        active: server.quietModeEnabled,
                        compact: true
                    ) {
                        server.quietModeEnabled.toggle()
                    }
                }

                // Mini Drop Zone
                HStack(spacing: 6) {
                    Image(systemName: vm.isMenuDropTargeted ? "arrow.down.doc.fill" : "tray.and.arrow.down")
                        .font(.caption)
                    Text(vm.isMenuDropTargeted ? "Drop files to send!" : "Drag & drop files here to send")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(vm.isMenuDropTargeted ? TWTheme.emerald : .secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(vm.isMenuDropTargeted ? TWTheme.emerald.opacity(0.14) : Color.primary.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            vm.isMenuDropTargeted ? TWTheme.emerald : Color.primary.opacity(0.14),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                        )
                )
                .onDrop(of: [.fileURL], isTargeted: $vm.isMenuDropTargeted) { providers in
                    handleDroppedFileProviders(providers) { url in
                        Task { @MainActor in vm.dropFile(url) }
                    }
                }

                if !server.activeTransfers.isEmpty {
                    GlassCard(cornerRadius: 10, padding: 8) {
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
                                        .tint(TWTheme.emerald)
                                }
                            }
                        }
                    }
                }
            } else {
                GlassCard(cornerRadius: 11, padding: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "wifi")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                        Text("No phone connected. Keep TwoWay running on Android on the same Wi-Fi.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let media = server.latestMedia, !media.title.isEmpty {
                GlassCard(cornerRadius: 10, padding: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "music.note")
                            .font(.caption)
                            .foregroundStyle(TWTheme.emerald)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(media.title).font(.caption.bold()).lineLimit(1)
                            Text(media.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button(action: { server.sendMediaCommand(.previous) }) {
                            Image(systemName: "backward.fill").font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        Button(action: { server.sendMediaCommand(media.isPlaying ? .pause : .play) }) {
                            Image(systemName: media.isPlaying ? "pause.fill" : "play.fill").font(.caption)
                        }
                        .buttonStyle(.borderless)
                        Button(action: { server.sendMediaCommand(.next) }) {
                            Image(systemName: "forward.fill").font(.caption2)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            if !server.notifications.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("RECENT NOTIFICATIONS")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(server.notifications.prefix(3)) { notif in
                        HStack(alignment: .top, spacing: 8) {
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
                            Button {
                                server.dismissNotification(notificationKey: notif.notificationKey)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(7)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
        .frame(width: 348)
        .onAppear {
            vm.startIfNeeded()
        }
    }
}

private struct PopoverTileButton: View {
    let icon: String
    let title: String
    var highlighted: Bool = false
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(highlighted ? TWTheme.emerald : .primary)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        highlighted
                        ? TWTheme.emerald.opacity(hover.isHovered ? 0.22 : 0.14)
                        : Color.primary.opacity(hover.isHovered ? 0.09 : 0.05)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(TWTheme.cardBorder(highlighted, hovered: hover.isHovered), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hover.isHovered = hovering
            }
        }
    }
}

struct LandingView: View {
    @ObservedObject var vm: LandingViewModel
    @ObservedObject var server: LocalServer
    @ObservedObject var notifications: MacNotificationManager

    private var tabSubtitle: String {
        switch vm.selectedTab {
        case .devices:
            return server.connectedPhones.isEmpty
                ? "Pair or auto-connect over Wi-Fi, Hotspot, or Tailscale"
                : "\(server.connectedPhones.count) Android device active • TLS 1.3"
        case .notifications:
            return "Reply to messages and manage live Android alerts"
        case .history:
            return "Recent clipboard clips, transferred files, and events"
        case .settings:
            return "Startup, permissions, updates, and network identity"
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left Translucent Sidebar
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    TwoWayBrandMark(size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TwoWay")
                            .font(.system(size: 14.5, weight: .bold))
                        HStack(spacing: 4) {
                            BreathingStatusDot(
                                color: !server.connectedPhones.isEmpty ? TWTheme.emerald : (server.isListening ? .orange : .red),
                                isPulsing: server.connectedPhones.isEmpty && server.isListening
                            )
                            Text(!server.connectedPhones.isEmpty
                                 ? "Connected"
                                 : (server.isListening ? "Searching" : "Offline"))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(!server.connectedPhones.isEmpty ? TWTheme.emerald : .secondary)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 26)

                VStack(spacing: 4) {
                    ForEach(MacTab.allCases) { tab in
                        SidebarNavButton(
                            title: tab.rawValue,
                            systemImage: tab.systemImage,
                            isSelected: vm.selectedTab == tab,
                            badgeCount: tab == .notifications ? server.notifications.count : 0
                        ) {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                                vm.selectedTab = tab
                            }
                        }
                    }
                }

                Spacer()

                if let media = server.latestMedia, !media.title.isEmpty {
                    GlassCard(cornerRadius: 12, padding: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("NOW PLAYING", systemImage: "waveform")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Circle()
                                    .fill(media.isPlaying ? TWTheme.emerald : Color.secondary)
                                    .frame(width: 5, height: 5)
                            }
                            HStack(spacing: 8) {
                                if let b64 = media.artworkBase64,
                                   let imgData = Data(base64Encoded: b64),
                                   let art = NSImage(data: imgData) {
                                    Image(nsImage: art)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 36, height: 36)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                } else {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(TWTheme.subtleAccentGradient)
                                        .frame(width: 36, height: 36)
                                        .overlay(Image(systemName: "music.note").font(.caption).foregroundStyle(TWTheme.emerald))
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
                                    .tint(TWTheme.emerald)
                            }
                            HStack(spacing: 14) {
                                Spacer()
                                Button { server.sendMediaCommand(.previous) } label: {
                                    Image(systemName: "backward.fill").font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                Button { server.sendMediaCommand(media.isPlaying ? .pause : .play) } label: {
                                    Image(systemName: media.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.caption)
                                        .foregroundStyle(TWTheme.emerald)
                                }
                                .buttonStyle(.borderless)
                                Button { server.sendMediaCommand(.next) } label: {
                                    Image(systemName: "forward.fill").font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                Spacer()
                            }
                        }
                    }
                }

                ControlPillButton(
                    icon: "qrcode",
                    title: vm.showPairingQR ? "Hide Pair QR" : "Pair Device",
                    active: vm.showPairingQR
                ) {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        vm.showPairingQR.toggle()
                        if vm.showPairingQR { vm.refreshQR() }
                        vm.selectedTab = .devices
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(14)
            .frame(width: 214)
            .frame(maxHeight: .infinity)
            .background(.ultraThinMaterial)

            Divider()

            // Main Canvas with subtle ambient glow
            ZStack(alignment: .topTrailing) {
                RadialGradient(
                    colors: [TWTheme.emerald.opacity(0.08), TWTheme.cyan.opacity(0.03), Color.clear],
                    center: .topTrailing,
                    startRadius: 20,
                    endRadius: 420
                )
                .ignoresSafeArea()

                VStack(alignment: .leading, spacing: 14) {
                    // Header Bar
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(vm.selectedTab.rawValue)
                                .font(.system(size: 20, weight: .bold))
                            Text(tabSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            if server.quietModeEnabled {
                                StatusBadgePill(icon: "moon.fill", text: "Quiet Mode", tint: .purple)
                            }
                            StatusBadgePill(
                                icon: "lock.fill",
                                text: server.boundPort > 0 ? "Port \(server.boundPort)" : "Starting",
                                tint: server.isListening ? TWTheme.emerald : .secondary
                            )
                        }
                    }
                    .padding(.top, 10)

                    if let update = vm.updater.availableUpdate {
                        GlassCard(cornerRadius: 12, padding: 12, highlighted: true) {
                            HStack(spacing: 10) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .foregroundStyle(TWTheme.emerald)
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
                                    .tint(TWTheme.emerald)
                                    .controlSize(.small)
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    if let err = vm.errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(err)
                                .foregroundStyle(.red)
                                .font(.caption)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if !server.activeTransfers.isEmpty {
                        FileTransfersBanner(
                            transfers: server.activeTransfers,
                            onCancel: { id in server.cancelTransfer(id: id) }
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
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
                        .padding(.bottom, 12)
                        .animation(.spring(response: 0.34, dampingFraction: 0.85), value: vm.selectedTab)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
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
            GlassCard(cornerRadius: 14, padding: 14, highlighted: true) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(TWTheme.emerald.opacity(0.16))
                            .frame(width: 40, height: 40)
                        Image(systemName: "lock.shield.fill")
                            .font(.title3)
                            .foregroundStyle(TWTheme.emerald)
                    }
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
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(TWTheme.emerald.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("Decline") { server.rejectPendingPinPairing() }
                        .buttonStyle(.bordered)
                    Button("Confirm") { server.confirmPendingPinPairing() }
                        .buttonStyle(.borderedProminent)
                        .tint(TWTheme.emerald)
                }
            }
        }

        // Incoming Call HUD
        if let call = server.latestCall {
            GlassCard(cornerRadius: 14, padding: 14, highlighted: true) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(TWTheme.emerald.opacity(0.18))
                            .frame(width: 38, height: 38)
                        Image(systemName: "phone.arrow.down.left.fill")
                            .foregroundStyle(TWTheme.emerald)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Incoming Call • \(call.state.rawValue)")
                            .font(.caption.bold())
                            .foregroundStyle(TWTheme.emerald)
                        Text("\(call.callerName) \(call.callerNumber)")
                            .font(.subheadline.bold())
                    }
                    Spacer()
                    if call.canDecline {
                        Button("Decline") { server.sendCallAction(callId: call.callId, action: .decline) }
                            .buttonStyle(.bordered)
                    }
                    if call.canAnswer {
                        Button("Answer") { server.sendCallAction(callId: call.callId, action: .answer) }
                            .buttonStyle(.borderedProminent)
                            .tint(TWTheme.emerald)
                    }
                }
            }
        }

        // Guarded File Confirmation
        ForEach(server.pendingConfirmations) { pending in
            GlassCard(cornerRadius: 12, padding: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Incoming file: \(pending.offer.fileName)")
                            .font(.caption.bold())
                        Text("\(pending.offer.fileSize) bytes • Confirmation required for scripts/archives")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reject") { server.rejectIncomingFile(transferId: pending.id) }
                        .buttonStyle(.bordered)
                    Button("Accept") { server.acceptIncomingFile(transferId: pending.id) }
                        .buttonStyle(.borderedProminent)
                        .tint(TWTheme.emerald)
                }
            }
        }

        // Connected & Previously Paired Devices
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("DEVICES")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .tracking(0.6)
                Spacer()
                StatusBadgePill(
                    icon: nil,
                    text: "\(server.connectedPhones.count)/\(server.maxConnectedPhones) Active",
                    tint: server.connectedPhones.isEmpty ? .secondary : TWTheme.emerald
                )
            }

            if server.connectedPhones.isEmpty && server.pairedDevices.isEmpty {
                GlassCard(cornerRadius: 16, padding: 26) {
                    VStack(spacing: 14) {
                        RadarPulseHero(icon: "iphone.gen3", color: server.isListening ? TWTheme.emerald : Color.secondary)
                        VStack(spacing: 4) {
                            Text("Ready for your phone")
                                .font(.headline)
                            Text("Open TwoWay on Android and scan the QR code or tap Nearby Mac to pair over Wi-Fi.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 340)
                        }
                        if !vm.showPairingQR {
                            Button("Show Pairing QR") {
                                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                                    vm.showPairingQR = true
                                    vm.refreshQR()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(TWTheme.emerald)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            } else if server.connectedPhones.isEmpty {
                GlassCard(cornerRadius: 14, padding: 14) {
                    HStack(spacing: 14) {
                        RadarPulseHero(icon: "wifi", color: Color.orange, size: 42)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Looking for your phone...")
                                .font(.subheadline.weight(.semibold))
                            Text("Make sure both devices are on the same Wi-Fi, Hotspot, or Tailscale network.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                ForEach(server.pairedDevices) { saved in
                    GlassCard(cornerRadius: 12, padding: 12) {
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
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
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
                GlassCard(cornerRadius: 14, padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("Phone Controls", systemImage: "slider.horizontal.3")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            ControlPillButton(
                                icon: server.isMirroringActive ? "stop.circle.fill" : "iphone.radiowaves.left.and.right",
                                title: server.isMirroringActive ? "Stop Mirror" : "Mirror Screen",
                                active: server.isMirroringActive,
                                compact: true
                            ) {
                                if server.isMirroringActive {
                                    server.stopScreenMirror()
                                } else {
                                    server.startScreenMirror()
                                }
                            }
                            ControlPillButton(
                                icon: "message.fill",
                                title: vm.showSmsComposer ? "Hide SMS" : "Quick SMS",
                                active: vm.showSmsComposer,
                                compact: true
                            ) {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                    vm.showSmsComposer.toggle()
                                }
                            }
                        }

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("RINGER")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .tracking(0.5)
                                SegmentedCapsuleBar(
                                    items: [
                                        CapsuleSegmentItem(id: "ring", icon: "bell.fill", label: "Ring", helpText: "Set phone to Ring") {
                                            server.sendDeviceControl("RING_NORMAL")
                                        },
                                        CapsuleSegmentItem(id: "vibrate", icon: "iphone.radiowaves.left.and.right", label: "Vibrate", helpText: "Set phone to Vibrate") {
                                            server.sendDeviceControl("RING_VIBRATE")
                                        },
                                        CapsuleSegmentItem(id: "silent", icon: "bell.slash.fill", label: "Silent", helpText: "Set phone to Silent") {
                                            server.sendDeviceControl("RING_SILENT")
                                        }
                                    ]
                                )
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("VOLUME")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .tracking(0.5)
                                SegmentedCapsuleBar(
                                    items: [
                                        CapsuleSegmentItem(id: "vdown", icon: "speaker.minus.fill", label: nil, helpText: "Volume Down") {
                                            server.sendDeviceControl("VOL_DOWN")
                                        },
                                        CapsuleSegmentItem(id: "vup", icon: "speaker.plus.fill", label: nil, helpText: "Volume Up") {
                                            server.sendDeviceControl("VOL_UP")
                                        }
                                    ]
                                )
                            }

                            Spacer()

                            VStack(alignment: .leading, spacing: 4) {
                                Text("CAPTURE")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .tracking(0.5)
                                SegmentedCapsuleBar(
                                    items: [
                                        CapsuleSegmentItem(id: "snap", icon: "camera.fill", label: "Snap", helpText: "Open camera on phone") {
                                            server.sendDeviceControl("CAMERA_SNAP")
                                        },
                                        CapsuleSegmentItem(id: "shot", icon: "camera.viewfinder", label: "Shot", helpText: "Take screenshot on phone") {
                                            server.sendDeviceControl("TAKE_SCREENSHOT")
                                        }
                                    ]
                                )
                            }
                        }

                        if vm.showSmsComposer {
                            Divider()
                            HStack(spacing: 8) {
                                TextField("Phone number (e.g. +1555...)", text: $vm.smsPhoneNumber)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 190)
                                TextField("Type SMS message...", text: $vm.smsMessage)
                                    .textFieldStyle(.roundedBorder)
                                Button("Send SMS") {
                                    server.sendComposeSms(phoneNumber: vm.smsPhoneNumber, message: vm.smsMessage)
                                    vm.smsMessage = ""
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(TWTheme.emerald)
                                .disabled(vm.smsPhoneNumber.trimmingCharacters(in: .whitespaces).isEmpty || vm.smsMessage.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                    }
                }

                if !server.hasAccessibilityPermission {
                    GlassCard(cornerRadius: 12, padding: 12) {
                        HStack(spacing: 10) {
                            Image(systemName: "hand.raised.fill")
                                .foregroundStyle(.orange)
                            Text("Grant Accessibility access so Android's Mac Remote (slides & trackpad) can control your cursor and keys.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Grant Access") { server.openAccessibilitySettings() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    .onAppear { server.refreshAccessibilityPermission() }
                }

                if server.isMirroringActive || server.mirrorFrameData != nil || !server.mirrorStatusText.isEmpty {
                    GlassCard(cornerRadius: 14, padding: 14, highlighted: server.isMirroringActive) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Phone Screen Mirror", systemImage: "iphone.radiowaves.left.and.right")
                                    .font(.subheadline.weight(.semibold))
                                if server.isMirroringActive {
                                    StatusBadgePill(icon: "dot.radiowaves.left.and.right", text: "LIVE", tint: TWTheme.emerald)
                                }
                                if !server.mirrorStatusText.isEmpty {
                                    Text(server.mirrorStatusText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Stop") { server.stopScreenMirror() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }

                            if let data = server.mirrorFrameData, let nsImage = NSImage(data: data) {
                                HStack {
                                    Spacer()
                                    Image(nsImage: nsImage)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(maxHeight: 380)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .padding(6)
                                        .background(Color.black.opacity(0.85))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                                .stroke(Color.white.opacity(0.14), lineWidth: 1.5)
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                        .shadow(color: Color.black.opacity(0.28), radius: 12, y: 6)
                                    Spacer()
                                }
                            } else {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Waiting for screen capture approval on your phone...")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                            }
                        }
                    }
                }

                // Recent Phone Photos Strip
                GlassCard(cornerRadius: 14, padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("Recent Phone Photos", systemImage: "photo.on.rectangle.angled")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if server.isLoadingRecentPhotos {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            ControlPillButton(icon: "arrow.clockwise", title: "Refresh", compact: true) {
                                server.requestRecentPhotos(limit: 12)
                            }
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
                                HStack(spacing: 10) {
                                    ForEach(server.recentPhotos) { item in
                                        RecentPhotoThumb(item: item) {
                                            server.pullRecentPhoto(id: item.id)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .onAppear {
                    if server.recentPhotos.isEmpty && !server.isLoadingRecentPhotos {
                        server.requestRecentPhotos(limit: 12)
                    }
                }

                let offlinePaired = server.pairedDevices.filter { server.connectedPhones[$0.id] == nil }
                if !offlinePaired.isEmpty {
                    Text("PREVIOUSLY PAIRED")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .tracking(0.6)
                        .padding(.top, 4)
                    ForEach(offlinePaired) { saved in
                        GlassCard(cornerRadius: 12, padding: 12) {
                            HStack(spacing: 12) {
                                Image(systemName: "iphone.gen3")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(saved.deviceName)
                                        .font(.subheadline.weight(.medium))
                                    Text("Android \(saved.osVersion) • Offline • Auto-connects on same Wi-Fi")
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
                        }
                    }
                }
            }
        }

        // Now Playing Media Controls
        if let media = server.latestMedia, !media.title.isEmpty {
            GlassCard(cornerRadius: 14, padding: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(TWTheme.subtleAccentGradient)
                        Image(systemName: "music.note")
                            .foregroundStyle(TWTheme.emerald)
                    }
                    .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(media.title).font(.subheadline.bold()).lineLimit(1)
                        Text(media.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    ControlPillButton(icon: "backward.fill", title: "Prev", compact: true) {
                        server.sendMediaCommand(.previous)
                    }
                    Button(media.isPlaying ? "Pause" : "Play") {
                        server.sendMediaCommand(media.isPlaying ? .pause : .play)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TWTheme.emerald)
                    .controlSize(.small)
                    ControlPillButton(icon: "forward.fill", title: "Next", compact: true) {
                        server.sendMediaCommand(.next)
                    }
                }
            }
        }

        // Pairing QR Card
        if server.connectedPhones.isEmpty || vm.showPairingQR {
            GlassCard(cornerRadius: 14, padding: 16) {
                HStack(alignment: .center, spacing: 18) {
                    Group {
                        if let qr = vm.qrImage {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 136, height: 136)
                                .padding(6)
                                .background(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(.quaternary)
                                .frame(width: 148, height: 148)
                                .overlay(ProgressView())
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Pair an Android Phone")
                            .font(.headline)
                        Text("Open TwoWay on Android and tap \"Scan Mac QR Code\" on the same Wi-Fi, Hotspot, or Tailscale.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        StatusBadgePill(
                            icon: "network",
                            text: "\(PairingQR.localWiFiIPv4() ?? "Unavailable") • Port \(server.boundPort)",
                            tint: .secondary
                        )

                        HStack(spacing: 8) {
                            ControlPillButton(icon: "arrow.clockwise", title: "Refresh QR", compact: true) {
                                vm.refreshQR()
                            }
                            ControlPillButton(
                                icon: vm.copiedURI ? "checkmark" : "doc.on.doc",
                                title: vm.copiedURI ? "Copied!" : "Copy Pair URI",
                                active: vm.copiedURI,
                                compact: true
                            ) {
                                vm.copyPairURI()
                            }
                            .disabled(vm.pairURI.isEmpty)
                        }
                        .padding(.top, 2)
                    }
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private var notificationsTabBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MIRRORED NOTIFICATIONS")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .tracking(0.6)
                Spacer()
                if !server.notifications.isEmpty {
                    ControlPillButton(icon: "trash", title: "Clear All", compact: true) {
                        vm.clearAllNotifications()
                    }
                }
                ControlPillButton(icon: "bell.badge", title: "Test Banner", compact: true) {
                    notifications.sendTestNotification()
                }
            }

            if notifications.authorizationStatus == .denied {
                GlassCard(cornerRadius: 12, padding: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "bell.slash.fill")
                            .foregroundStyle(.orange)
                        Text("macOS notifications are disabled for TwoWay. Enable them in System Settings to see Apple-style banners.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
            } else if notifications.authorizationStatus == .notDetermined {
                GlassCard(cornerRadius: 12, padding: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "bell.badge.fill")
                            .foregroundStyle(TWTheme.emerald)
                        Text("Allow macOS notifications so Android alerts pop up like native Apple banners.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Allow Notifications") {
                            notifications.requestAuthorization()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(TWTheme.emerald)
                        .controlSize(.small)
                    }
                }
            }

            if let err = notifications.lastDeliveryError {
                Text("Notification error: \(err)")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            if server.notifications.isEmpty {
                GlassCard(cornerRadius: 16, padding: 28) {
                    VStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(TWTheme.subtleAccentGradient)
                                .frame(width: 48, height: 48)
                            Image(systemName: "tray")
                                .font(.title3)
                                .foregroundStyle(TWTheme.emerald)
                        }
                        Text("Inbox is clear")
                            .font(.headline)
                        Text("Notifications from your Android phone will appear here and as native macOS banners.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                ForEach(server.notifications) { notif in
                    GlassCard(cornerRadius: 12, padding: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                ZStack {
                                    Circle()
                                        .fill(TWTheme.subtleAccentGradient)
                                        .frame(width: 30, height: 30)
                                    Text(String(notif.appName.prefix(1)).uppercased())
                                        .font(.caption.bold())
                                        .foregroundStyle(TWTheme.emerald)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(notif.appName)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(TWTheme.emerald)
                                    Text(notif.title)
                                        .font(.subheadline.weight(.semibold))
                                }
                                Spacer()
                                Button {
                                    server.dismissNotification(notificationKey: notif.notificationKey)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(5)
                                        .background(Color.primary.opacity(0.06))
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.borderless)
                                .help("Dismiss on Mac & Phone")
                            }

                            Text(notif.isSensitive ? "[Sensitive notification: Content protected by Android]" : notif.body)
                                .font(.caption)
                                .foregroundStyle(.secondary)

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
                                HStack(spacing: 8) {
                                    TextField("Reply on phone...", text: draftBinding)
                                        .textFieldStyle(.roundedBorder)
                                        .onSubmit(submitReply)
                                    Button("Send", action: submitReply)
                                        .buttonStyle(.borderedProminent)
                                        .tint(TWTheme.emerald)
                                        .disabled(trimmedReply.isEmpty)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var historyTabBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !server.clipboardHistory.isEmpty {
                GlassCard(cornerRadius: 14, padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Recent Shared Clips", systemImage: "doc.on.clipboard")
                            .font(.subheadline.weight(.semibold))
                        ForEach(server.clipboardHistory.prefix(5), id: \.self) { clip in
                            HStack(spacing: 8) {
                                Text(clip)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                ControlPillButton(icon: "doc.on.doc", title: "Copy", compact: true) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(clip, forType: .string)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }

            HStack {
                Text("SYNC HISTORY")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .tracking(0.6)
                Spacer()
                if !server.history.isEmpty {
                    ControlPillButton(icon: "trash", title: "Clear", compact: true) {
                        server.clearHistory()
                    }
                }
            }

            if server.history.isEmpty {
                GlassCard(cornerRadius: 16, padding: 28) {
                    VStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(TWTheme.subtleAccentGradient)
                                .frame(width: 48, height: 48)
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.title3)
                                .foregroundStyle(TWTheme.emerald)
                        }
                        Text("No sync history yet")
                            .font(.headline)
                        Text("Notifications, clipboard copies, files, calls, and links will appear here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                ForEach(server.history) { entry in
                    let iconColor = historyColor(for: entry.category)
                    let row = GlassCard(cornerRadius: 12, padding: 11) {
                        HStack(alignment: .center, spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(iconColor.opacity(0.14))
                                    .frame(width: 30, height: 30)
                                Image(systemName: historyIcon(for: entry.category))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(iconColor)
                            }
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
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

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
        case "notification": return "bell.fill"
        case "clipboard": return "doc.on.clipboard.fill"
        case "file": return "doc.fill"
        case "link": return "link"
        case "call": return "phone.fill"
        default: return "arrow.left.arrow.right"
        }
    }

    private func historyColor(for category: String) -> Color {
        switch category {
        case "device": return TWTheme.emerald
        case "notification": return .orange
        case "clipboard": return TWTheme.cyan
        case "file": return .blue
        case "link": return .purple
        case "call": return .pink
        default: return .secondary
        }
    }

    @ViewBuilder
    private var settingsTabBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            GlassCard(cornerRadius: 14, padding: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("General")
                        .font(.headline)
                    Toggle(isOn: Binding(
                        get: { vm.launchAtLogin },
                        set: { vm.setLaunchAtLogin($0) }
                    )) {
                        Label("Launch TwoWay at Login", systemImage: "power")
                            .font(.subheadline)
                    }
                    Toggle(isOn: Binding(
                        get: { vm.server.batteryAlertsEnabled },
                        set: { vm.server.batteryAlertsEnabled = $0 }
                    )) {
                        Label("Phone Battery Alerts (<= 15% & 100%)", systemImage: "battery.100.bolt")
                            .font(.subheadline)
                    }
                    Toggle(isOn: Binding(
                        get: { vm.server.quietModeEnabled },
                        set: { vm.server.quietModeEnabled = $0 }
                    )) {
                        Label("Quiet Mode (Mute notification popups)", systemImage: "moon.fill")
                            .font(.subheadline)
                    }

                    Divider()

                    HStack {
                        Label("Accessibility (Mac Remote)", systemImage: "hand.raised.fill")
                            .font(.subheadline)
                        Spacer()
                        StatusBadgePill(
                            icon: vm.server.hasAccessibilityPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            text: vm.server.hasAccessibilityPermission ? "Granted" : "Not Granted",
                            tint: vm.server.hasAccessibilityPermission ? TWTheme.emerald : .orange
                        )
                        if !vm.server.hasAccessibilityPermission {
                            Button("Open Settings") { vm.server.openAccessibilitySettings() }
                                .controlSize(.small)
                        }
                    }

                    HStack {
                        Label("App Updates", systemImage: "arrow.triangle.2.circlepath")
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
                        Label("Incoming Files Folder", systemImage: "folder.fill")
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
            }

            GlassCard(cornerRadius: 14, padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Security & Network", systemImage: "lock.shield.fill")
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
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct RecentPhotoThumb: View {
    let item: RecentPhotoItem
    let onPull: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: onPull) {
            ZStack(alignment: .bottomTrailing) {
                if let data = Data(base64Encoded: item.thumbnailBase64),
                   let nsImage = NSImage(data: data) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(.quaternary)
                        .frame(width: 76, height: 76)
                        .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                }
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.white, TWTheme.emerald)
                    .padding(4)
                    .opacity(hover.isHovered ? 1.0 : 0.85)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(hover.isHovered ? TWTheme.emerald : Color.primary.opacity(0.10), lineWidth: 1)
            )
            .scaleEffect(hover.isHovered ? 1.04 : 1.0)
        }
        .buttonStyle(.plain)
        .help("Pull \(item.fileName) to Downloads/TwoWay")
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                hover.isHovered = hovering
            }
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
        GlassCard(cornerRadius: 16, padding: 14, highlighted: isDropTargeted) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(TWTheme.accentGradient)
                        Image(systemName: "iphone.gen3")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(phone.deviceName)
                                .font(.system(size: 14.5, weight: .bold))
                            HStack(spacing: 4) {
                                BreathingStatusDot(color: TWTheme.emerald, isPulsing: true)
                                Text(isSelected ? "Active" : "Connected")
                                    .font(.caption2.weight(.semibold))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(TWTheme.emerald.opacity(0.14))
                            .foregroundStyle(TWTheme.emerald)
                            .clipShape(Capsule())
                        }
                        HStack(spacing: 6) {
                            StatusBadgePill(icon: "cpu", text: "Android \(phone.osVersion)", tint: .secondary)
                            if let bat = phone.battery {
                                StatusBadgePill(
                                    icon: bat.isCharging ? "bolt.fill" : "battery.75",
                                    text: "\(bat.levelPercent)%",
                                    tint: bat.levelPercent <= 20 ? .orange : TWTheme.emerald
                                )
                                StatusBadgePill(
                                    icon: bat.networkType == "wifi" ? "wifi" : "antenna.radiowaves.left.and.right",
                                    text: bat.networkType == "wifi" ? "Wi-Fi" : bat.networkType.uppercased(),
                                    tint: .secondary
                                )
                            }
                        }
                    }
                    Spacer()
                    if !isSelected {
                        Button("Select", action: onSelect)
                            .buttonStyle(.bordered)
                    }
                    Button("Disconnect", role: .destructive, action: onDisconnect)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                // 4-up Bento Quick Actions
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    BentoActionTile(icon: "arrow.up.doc.fill", title: "Send Files", subtitle: "Files & folders", highlighted: true, action: onSendFile)
                    BentoActionTile(icon: "doc.on.clipboard", title: "Clipboard", subtitle: "Text & images", highlighted: false, action: onSyncClipboard)
                    BentoActionTile(icon: "bell.badge.waveform", title: "Find Phone", subtitle: "Ring 8s", highlighted: false, action: onRingPhone)
                    BentoActionTile(icon: "arrow.up.right.square", title: "Open Link", subtitle: "From clipboard", highlighted: false, action: onSendLink)
                }

                HStack(spacing: 6) {
                    Image(systemName: isDropTargeted ? "arrow.down.doc.fill" : "tray.and.arrow.down")
                        .font(.caption)
                    Text(isDropTargeted ? "Drop files or folders to send to \(phone.deviceName)" : "Drag & drop files or folders here to send wirelessly")
                        .font(.caption2.weight(.medium))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isDropTargeted ? TWTheme.emerald.opacity(0.14) : Color.primary.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? TWTheme.emerald : Color.primary.opacity(0.12),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 3])
                        )
                )
                .foregroundStyle(isDropTargeted ? TWTheme.emerald : .secondary)
            }
        }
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
        GlassCard(cornerRadius: 12, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("File Transfers", systemImage: "arrow.up.arrow.down.circle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(TWTheme.emerald)
                    Spacer()
                    StatusBadgePill(icon: nil, text: "\(transfers.count)", tint: .secondary)
                }
                ForEach(transfers) { transfer in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: transfer.direction == .sending ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                                .foregroundStyle(transfer.isFinished ? TWTheme.emerald : TWTheme.cyan)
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
                            .tint(TWTheme.emerald)
                    }
                }
            }
        }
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
