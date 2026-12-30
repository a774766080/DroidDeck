import AppKit
import SwiftUI

public enum AppAppearance: String, CaseIterable, Identifiable {
    case dark = "dark"
    case system = "system"
    case light = "light"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dark: return "深色"
        case .system: return "自动"
        case .light: return "浅色"
        }
    }

    public var icon: String {
        switch self {
        case .dark: return "moon.stars.fill"
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .system: return nil
        case .light: return .light
        }
    }
}

public enum InstanceFilter: String, CaseIterable, Identifiable {
    case all = "all"
    case running = "running"
    case native = "native"
    case background = "background"
    case stopped = "stopped"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部设备"
        case .running: return "运行中"
        case .native: return "原生窗口"
        case .background: return "后台挂机"
        case .stopped: return "已停止"
        }
    }

    public var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .running: return "play.circle"
        case .native: return "macwindow"
        case .background: return "moon.zzz"
        case .stopped: return "stop.circle"
        }
    }
}

public enum LayoutMode: String, CaseIterable, Identifiable {
    case list
    case grid

    public var id: String { rawValue }
}

/// Unified MuMu Pro / BlueStacks-inspired visual tokens for DroidDeck.
public enum DeckTheme {
    public static let brandStart = Color(red: 0.06, green: 0.74, blue: 0.52) // Emerald
    public static let brandEnd = Color(red: 0.03, green: 0.64, blue: 0.78)   // Cyan-Teal
    public static let brandGradient = LinearGradient(
        colors: [brandStart, brandEnd],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let accent = Color(red: 0.08, green: 0.76, blue: 0.56)
    public static let syncBlue = Color(red: 0.24, green: 0.58, blue: 0.98)
    public static let amber = Color(red: 0.96, green: 0.64, blue: 0.16)
    public static let danger = Color(red: 0.93, green: 0.30, blue: 0.32)
    public static let purple = Color(red: 0.66, green: 0.45, blue: 0.98)

    public static func canvasBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.075, green: 0.086, blue: 0.106)
            : Color(red: 0.955, green: 0.965, blue: 0.978)
    }

    public static func sidebarBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.058, green: 0.067, blue: 0.084)
            : Color(red: 0.925, green: 0.938, blue: 0.956)
    }

    public static func cardBackground(_ scheme: ColorScheme, hovered: Bool = false, selected: Bool = false) -> Color {
        if scheme == .dark {
            if selected { return Color(red: 0.09, green: 0.155, blue: 0.165) }
            if hovered { return Color(red: 0.125, green: 0.142, blue: 0.172) }
            return Color(red: 0.102, green: 0.116, blue: 0.142)
        } else {
            if selected { return Color(red: 0.90, green: 0.975, blue: 0.955) }
            if hovered { return Color.white }
            return Color.white.opacity(0.92)
        }
    }

    public static func elevatedSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.13, green: 0.148, blue: 0.18)
            : Color.white
    }

    public static func border(_ scheme: ColorScheme, highlighted: Bool = false) -> Color {
        if highlighted { return accent.opacity(0.65) }
        return scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
    }

    public static func subtleDivider(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.07)
    }
}

/// Displays the exact bundled macOS AppIcon with a crisp SwiftUI fallback for debug runs.
public struct BrandAppIconView: View {
    let size: CGFloat

    public init(size: CGFloat = 34) {
        self.size = size
    }

    public var body: some View {
        Group {
            if let nsImage = NSImage(named: NSImage.applicationIconName),
               Bundle.main.bundleURL.pathExtension == "app" {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(DeckTheme.brandGradient)
                        .frame(width: size, height: size)
                    Image(systemName: "iphone.gen3")
                        .font(.system(size: size * 0.48, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
    }
}

/// Compact pill badge used for specs, ROOT, sync state, and notes.
public struct DeckBadge: View {
    let text: String
    var icon: String? = nil
    var tint: Color = .secondary
    var filled: Bool = false

    public init(_ text: String, icon: String? = nil, tint: Color = .secondary, filled: Bool = false) {
        self.text = text
        self.icon = icon
        self.tint = tint
        self.filled = filled
    }

    public var body: some View {
        HStack(spacing: 3.5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .foregroundStyle(filled ? Color.white : tint)
        .background(
            Capsule().fill(filled ? tint : tint.opacity(0.14))
        )
        .overlay(
            Capsule().stroke(tint.opacity(filled ? 0 : 0.25), lineWidth: 0.6)
        )
    }
}

/// Stylized mini Android phone device icon reflecting live state (running/native/background/stopped).
public struct DeviceAvatarView: View {
    public enum VisualState {
        case stopped
        case busy
        case activeWindow
        case background
        case syncMaster
    }

    let state: VisualState
    let size: CGFloat

    public init(state: VisualState, size: CGFloat = 40) {
        self.state = state
        self.size = size
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(backgroundGradient)
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                        .stroke(borderColor, lineWidth: 1)
                )
                .shadow(color: glowColor, radius: state == .stopped ? 0 : 6, y: 2)

            // Inner phone bezel
            RoundedRectangle(cornerRadius: size * 0.13, style: .continuous)
                .fill(screenFill)
                .frame(width: size * 0.50, height: size * 0.72)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.13, style: .continuous)
                        .stroke(Color.white.opacity(state == .stopped ? 0.14 : 0.45), lineWidth: 1)
                )
                .overlay {
                    switch state {
                    case .busy:
                        ProgressView()
                            .controlSize(.mini)
                    case .syncMaster:
                        Image(systemName: "link")
                            .font(.system(size: size * 0.24, weight: .bold))
                            .foregroundStyle(.white)
                    case .activeWindow:
                        Image(systemName: "play.fill")
                            .font(.system(size: size * 0.20, weight: .bold))
                            .foregroundStyle(.white.opacity(0.95))
                    case .background:
                        Image(systemName: "moon.zzz.fill")
                            .font(.system(size: size * 0.20, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                    case .stopped:
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.white.opacity(0.22))
                            .frame(width: size * 0.18, height: 2)
                            .offset(y: size * 0.24)
                    }
                }
        }
    }

    private var backgroundGradient: LinearGradient {
        switch state {
        case .syncMaster:
            return LinearGradient(
                colors: [Color(red: 0.18, green: 0.45, blue: 0.96), Color(red: 0.40, green: 0.30, blue: 0.94)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .activeWindow:
            return LinearGradient(
                colors: [Color(red: 0.05, green: 0.65, blue: 0.46), Color(red: 0.04, green: 0.48, blue: 0.64)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .background:
            return LinearGradient(
                colors: [Color(red: 0.82, green: 0.48, blue: 0.10), Color(red: 0.64, green: 0.32, blue: 0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .busy:
            return LinearGradient(
                colors: [Color(red: 0.16, green: 0.42, blue: 0.72), Color(red: 0.12, green: 0.28, blue: 0.56)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .stopped:
            return LinearGradient(
                colors: [Color.gray.opacity(0.22), Color.gray.opacity(0.14)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }

    private var screenFill: Color {
        switch state {
        case .stopped: return Color.black.opacity(0.28)
        default: return Color.white.opacity(0.16)
        }
    }

    private var borderColor: Color {
        switch state {
        case .stopped: return Color.primary.opacity(0.10)
        default: return Color.white.opacity(0.24)
        }
    }

    private var glowColor: Color {
        switch state {
        case .activeWindow: return DeckTheme.accent.opacity(0.32)
        case .syncMaster: return DeckTheme.syncBlue.opacity(0.38)
        case .background: return DeckTheme.amber.opacity(0.28)
        case .busy: return Color.blue.opacity(0.25)
        case .stopped: return .clear
        }
    }
}

/// Primary emerald-cyan gradient CTA button styled like modern desktop pro tools.
public struct DeckPrimaryButtonStyle: ButtonStyle {
    var compact: Bool = false
    var tintGradient: LinearGradient? = nil

    public init(compact: Bool = false, tintGradient: LinearGradient? = nil) {
        self.compact = compact
        self.tintGradient = tintGradient
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fontSize: CGFloat = compact ? 11.5 : 12.5
        let padH: CGFloat = compact ? 10 : 14
        let padV: CGFloat = compact ? 5.5 : 7.5
        let radius: CGFloat = compact ? 7 : 8

        return configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.white)
            .padding(.horizontal, padH)
            .padding(.vertical, padV)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(tintGradient ?? DeckTheme.brandGradient)
                    .opacity(configuration.isPressed ? 0.82 : 1.0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 0.75)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Subtle surface button with smooth hover highlight.
public struct DeckSecondaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    var compact: Bool = false
    var destructive: Bool = false

    public init(compact: Bool = false, destructive: Bool = false) {
        self.compact = compact
        self.destructive = destructive
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fontSize: CGFloat = compact ? 11.5 : 12.5
        let padH: CGFloat = compact ? 9 : 11
        let padV: CGFloat = compact ? 5.5 : 7.0
        let radius: CGFloat = compact ? 7 : 8
        let backgroundColor: Color
        if destructive {
            backgroundColor = DeckTheme.danger.opacity(configuration.isPressed ? 0.22 : 0.12)
        } else if scheme == .dark {
            backgroundColor = Color.white.opacity(configuration.isPressed ? 0.14 : 0.08)
        } else {
            backgroundColor = Color.black.opacity(configuration.isPressed ? 0.10 : 0.05)
        }
        let strokeColor: Color = destructive ? DeckTheme.danger.opacity(0.32) : DeckTheme.border(scheme)

        return configuration.label
            .font(.system(size: fontSize, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(destructive ? DeckTheme.danger : Color.primary)
            .padding(.horizontal, padH)
            .padding(.vertical, padV)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(strokeColor, lineWidth: 0.8)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
