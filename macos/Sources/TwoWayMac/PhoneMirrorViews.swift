import SwiftUI
import TwoWayCore
import AppKit

final class MirrorUIState: ObservableObject {
    @Published var alwaysOnTop: Bool = true
    @Published var copiedSnapshot: Bool = false
    @Published var savedSnapshotBanner: String? = nil
    @Published var remoteText: String = ""
    init() {}
}

struct WindowLevelSetter: NSViewRepresentable {
    let alwaysOnTop: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.level = alwaysOnTop ? .floating : .normal
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            nsView.window?.level = alwaysOnTop ? .floating : .normal
        }
    }
}

struct MirrorPopoutWindowView: View {
    @ObservedObject var vm: LandingViewModel
    @ObservedObject var server: LocalServer
    @StateObject private var uiState = MirrorUIState()

    var body: some View {
        VStack(spacing: 12) {
            PhoneMirrorCard(
                server: server,
                uiState: uiState,
                isPopout: true,
                onPopOut: {}
            )
        }
        .padding(14)
        .frame(minWidth: 360, minHeight: 560)
        .background(WindowLevelSetter(alwaysOnTop: uiState.alwaysOnTop))
        .onAppear {
            vm.startIfNeeded()
        }
    }
}

struct PhoneMirrorCard: View {
    @ObservedObject var server: LocalServer
    @ObservedObject var uiState: MirrorUIState
    let isPopout: Bool
    let onPopOut: () -> Void

    var body: some View {
        GlassCard(cornerRadius: 14, padding: 14, highlighted: server.isMirroringActive) {
            VStack(alignment: .leading, spacing: 10) {
                // Header Row
                HStack(spacing: 8) {
                    Label("Phone Screen Mirror", systemImage: "iphone.radiowaves.left.and.right")
                        .font(.subheadline.weight(.semibold))

                    if server.isMirroringActive {
                        StatusBadgePill(icon: "dot.radiowaves.left.and.right", text: "LIVE", tint: TWTheme.emerald)
                    }

                    if !server.mirrorStatusText.isEmpty {
                        Text(server.mirrorStatusText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if isPopout {
                        ControlPillButton(
                            icon: uiState.alwaysOnTop ? "pin.fill" : "pin",
                            title: uiState.alwaysOnTop ? "Pinned" : "Pin",
                            active: uiState.alwaysOnTop,
                            compact: true
                        ) {
                            uiState.alwaysOnTop.toggle()
                        }
                    } else {
                        ControlPillButton(icon: "macwindow.on.rectangle", title: "Pop Out", compact: true, action: onPopOut)
                    }

                    Button("Stop") { server.stopScreenMirror() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                // Controls Toolbar: Quality + Snapshot + Copy + Record
                HStack(spacing: 8) {
                    SegmentedCapsuleBar(
                        items: [
                            CapsuleSegmentItem(id: "Eco", icon: "tortoise.fill", label: "Eco", helpText: "420p @ 12fps (Low bandwidth)") {
                                server.setScreenMirrorPreset("Eco")
                            },
                            CapsuleSegmentItem(id: "Balanced", icon: "gauge.medium", label: "Balanced", helpText: "540p @ 15fps") {
                                server.setScreenMirrorPreset("Balanced")
                            },
                            CapsuleSegmentItem(id: "HD", icon: "sparkles", label: "HD", helpText: "720p @ 24fps (Sharp)") {
                                server.setScreenMirrorPreset("HD")
                            }
                        ],
                        selectedId: server.mirrorQualityPreset,
                        compact: true
                    )

                    Spacer()

                    ControlPillButton(
                        icon: "camera.fill",
                        title: "Save",
                        compact: true
                    ) {
                        if let url = server.saveMirrorSnapshot() {
                            uiState.savedSnapshotBanner = "Saved \(url.lastPathComponent)"
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                                uiState.savedSnapshotBanner = nil
                            }
                        }
                    }

                    ControlPillButton(
                        icon: uiState.copiedSnapshot ? "checkmark" : "doc.on.doc",
                        title: uiState.copiedSnapshot ? "Copied" : "Copy",
                        active: uiState.copiedSnapshot,
                        compact: true
                    ) {
                        if server.copyMirrorSnapshot() {
                            uiState.copiedSnapshot = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                uiState.copiedSnapshot = false
                            }
                        }
                    }

                    ControlPillButton(
                        icon: server.isRecordingMirror ? "stop.circle.fill" : "record.circle",
                        title: server.isRecordingMirror ? "Stop Rec" : "Record",
                        active: server.isRecordingMirror,
                        compact: true
                    ) {
                        if server.isRecordingMirror {
                            server.stopMirrorRecording()
                        } else {
                            server.startMirrorRecording()
                        }
                    }
                }

                if let banner = uiState.savedSnapshotBanner {
                    Text(banner)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(TWTheme.emerald)
                }

                // Live Interactive Mirror Bezel
                if let data = server.mirrorFrameData, let nsImage = NSImage(data: data) {
                    HStack {
                        Spacer()
                        GeometryReader { geo in
                            Image(nsImage: nsImage)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onEnded { value in
                                            let w = max(1, geo.size.width)
                                            let h = max(1, geo.size.height)
                                            let startX = min(1, max(0, value.startLocation.x / w))
                                            let startY = min(1, max(0, value.startLocation.y / h))
                                            let endX = min(1, max(0, value.location.x / w))
                                            let endY = min(1, max(0, value.location.y / h))
                                            let dist = hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
                                            if dist < 10 {
                                                server.sendMirrorInput(MirrorInputPayload(action: "TAP", x: endX, y: endY))
                                            } else {
                                                server.sendMirrorInput(
                                                    MirrorInputPayload(
                                                        action: "SWIPE",
                                                        x: startX,
                                                        y: startY,
                                                        x2: endX,
                                                        y2: endY,
                                                        durationMs: 220
                                                    )
                                                )
                                            }
                                        }
                                )
                        }
                        .aspectRatio(nsImage.size.width > 0 && nsImage.size.height > 0 ? nsImage.size.width / nsImage.size.height : 9.0 / 19.5, contentMode: .fit)
                        .frame(maxHeight: isPopout ? 540 : 390)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(6)
                        .background(Color.black.opacity(0.88))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 1.5)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: Color.black.opacity(0.28), radius: 12, y: 6)
                        Spacer()
                    }

                    // Bottom Android Navigation + Quick Type Bar
                    HStack(spacing: 8) {
                        SegmentedCapsuleBar(
                            items: [
                                CapsuleSegmentItem(id: "back", icon: "chevron.left", label: "Back", helpText: "Android Back (requires TwoWay Remote Touch)") {
                                    server.sendMirrorInput(MirrorInputPayload(action: "BACK"))
                                },
                                CapsuleSegmentItem(id: "home", icon: "circle", label: "Home", helpText: "Android Home (requires TwoWay Remote Touch)") {
                                    server.sendMirrorInput(MirrorInputPayload(action: "HOME"))
                                },
                                CapsuleSegmentItem(id: "recents", icon: "square.on.square", label: "Recents", helpText: "Android Recents (requires TwoWay Remote Touch)") {
                                    server.sendMirrorInput(MirrorInputPayload(action: "RECENTS"))
                                }
                            ],
                            compact: true
                        )

                        TextField("Type into phone...", text: $uiState.remoteText)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                            .onSubmit {
                                let txt = uiState.remoteText
                                if !txt.isEmpty {
                                    server.sendMirrorInput(MirrorInputPayload(action: "TEXT", text: txt))
                                    uiState.remoteText = ""
                                }
                            }
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(server.isMirroringActive
                             ? "Waiting for first frame..."
                             : "Waiting for screen capture approval on your phone...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                }
            }
        }
    }
}
