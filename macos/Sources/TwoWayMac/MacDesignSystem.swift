import SwiftUI
import AppKit

enum TWTheme {
    static let emerald = Color(red: 0.204, green: 0.827, blue: 0.600)
    static let cyan = Color(red: 0.024, green: 0.714, blue: 0.831)
    static let darkSurface = Color(red: 0.059, green: 0.090, blue: 0.165)

    static let accentGradient = LinearGradient(
        colors: [emerald, cyan],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let subtleAccentGradient = LinearGradient(
        colors: [emerald.opacity(0.18), cyan.opacity(0.12)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static func cardFill(_ highlighted: Bool = false) -> Color {
        highlighted ? emerald.opacity(0.10) : Color(nsColor: .controlBackgroundColor).opacity(0.55)
    }

    static func cardBorder(_ highlighted: Bool = false, hovered: Bool = false) -> Color {
        if highlighted { return emerald.opacity(hovered ? 0.55 : 0.35) }
        return Color.primary.opacity(hovered ? 0.16 : 0.08)
    }
}

final class HoverState: ObservableObject {
    @Published var isHovered = false
    init() {}
}

struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 14
    var highlighted: Bool = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(TWTheme.cardFill(highlighted))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(TWTheme.cardBorder(highlighted), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct SidebarNavButton: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    var badgeCount: Int = 0
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? TWTheme.emerald : .secondary)
                    .frame(width: 18)

                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)

                Spacer()

                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(TWTheme.emerald.opacity(0.18))
                        .foregroundStyle(TWTheme.emerald)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                        ? TWTheme.emerald.opacity(0.14)
                        : (hover.isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(isSelected ? TWTheme.emerald.opacity(0.28) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                hover.isHovered = hovering
            }
        }
    }
}

struct BentoActionTile: View {
    let icon: String
    let title: String
    let subtitle: String
    let highlighted: Bool
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(highlighted ? TWTheme.emerald.opacity(0.18) : Color.primary.opacity(0.06))
                        .frame(width: 32, height: 32)
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(highlighted ? TWTheme.emerald : .primary)
                }

                VStack(spacing: 1) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        highlighted
                        ? TWTheme.emerald.opacity(hover.isHovered ? 0.16 : 0.10)
                        : Color.primary.opacity(hover.isHovered ? 0.08 : 0.04)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(TWTheme.cardBorder(highlighted, hovered: hover.isHovered), lineWidth: 1)
            )
            .scaleEffect(hover.isHovered ? 1.015 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                hover.isHovered = hovering
            }
        }
    }
}

struct ControlPillButton: View {
    let icon: String
    let title: String
    var active: Bool = false
    var compact: Bool = false
    var fillWidth: Bool = false
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: compact ? 10 : 11.5, weight: .semibold))
                Text(title)
                    .font(.system(size: compact ? 11 : 12, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 5 : 7)
            .foregroundStyle(active ? TWTheme.emerald : .primary)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        active
                        ? TWTheme.emerald.opacity(hover.isHovered ? 0.22 : 0.14)
                        : Color.primary.opacity(hover.isHovered ? 0.10 : 0.05)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        active ? TWTheme.emerald.opacity(0.40) : Color.primary.opacity(hover.isHovered ? 0.16 : 0.09),
                        lineWidth: 1
                    )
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

struct CapsuleSegmentItem: Identifiable {
    let id: String
    let icon: String
    let label: String?
    let helpText: String
    let action: () -> Void
}

struct SegmentedCapsuleBar: View {
    let items: [CapsuleSegmentItem]
    var selectedId: String? = nil
    var compact: Bool = false
    var fillWidth: Bool = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                SegmentPillItemButton(
                    item: item,
                    isSelected: selectedId == item.id,
                    compact: compact,
                    fillWidth: fillWidth
                )
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct SegmentPillItemButton: View {
    let item: CapsuleSegmentItem
    let isSelected: Bool
    let compact: Bool
    let fillWidth: Bool

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: item.action) {
            HStack(spacing: 4) {
                Image(systemName: item.icon)
                    .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                if let label = item.label {
                    Text(label)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .padding(.horizontal, item.label == nil ? (compact ? 8 : 10) : (compact ? 8 : 10))
            .padding(.vertical, compact ? 5 : 6)
            .foregroundStyle(isSelected ? TWTheme.emerald : .primary)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isSelected
                        ? TWTheme.emerald.opacity(0.16)
                        : (hover.isHovered ? Color.primary.opacity(0.08) : Color.clear)
                    )
            )
        }
        .buttonStyle(.plain)
        .help(item.helpText)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hover.isHovered = hovering
            }
        }
    }
}

struct StatusBadgePill: View {
    let icon: String?
    let text: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(tint)
        .background(tint.opacity(0.12))
        .clipShape(Capsule())
    }
}

struct BreathingStatusDot: View {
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

struct RadarPulseHero: View {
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
