import SwiftUI

/// Adaptive macOS 14–27 (Tahoe / Liquid Glass) styling tokens, hover styles, and keycap badges.
enum UIStyle {
    static let cardRadius: CGFloat = 12
    static let rowRadius: CGFloat = 8      // concentric with 12pt card - 4pt inset
    static let panelRadius: CGFloat = 16
    static let tabTrackRadius: CGFloat = 10
    static let tabPillRadius: CGFloat = 8

    /// Brand accent: muted teal. Used only for active states (toggles on, sliders, selected tab, "Guarding").
    static let accent = Color(red: 0x4F / 255, green: 0xB3 / 255, blue: 0xA5 / 255)
    static let amber = Color(red: 0xE9 / 255, green: 0xA2 / 255, blue: 0x3B / 255)

    /// System-Settings-style icon tile palette (slightly muted, warm-neutral friendly).
    enum Tile {
        static let blue   = Color(red: 0x4F / 255, green: 0x8C / 255, blue: 0xF0 / 255)
        static let purple = Color(red: 0x9A / 255, green: 0x78 / 255, blue: 0xE0 / 255)
        static let orange = Color(red: 0xE8 / 255, green: 0x96 / 255, blue: 0x3C / 255)
        static let green  = Color(red: 0x5B / 255, green: 0xBF / 255, blue: 0x72 / 255)
        static let red    = Color(red: 0xE0 / 255, green: 0x62 / 255, blue: 0x5A / 255)
        static let indigo = Color(red: 0x6E / 255, green: 0x72 / 255, blue: 0xD8 / 255)
        static let pink   = Color(red: 0xE0 / 255, green: 0x66 / 255, blue: 0x8A / 255)
        static let gray   = Color(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255)

        /// Maps the legacy SwiftUI system colors used across the views onto the tile palette.
        static func from(_ c: Color) -> Color {
            switch c {
            case .blue, .cyan:   return blue
            case .purple:        return purple
            case .orange, .yellow: return orange
            case .green, .mint:  return green
            case .red:           return red
            case .indigo:        return indigo
            case .pink:          return pink
            case .teal:          return UIStyle.accent
            case .gray, .secondary: return gray
            default:             return c
            }
        }
    }
}

// MARK: - Solid Icon Tile (System Settings style)

/// Rounded square filled with a solid tint and a white SF Symbol, as in System Settings rows.
struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 24

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .fill(UIStyle.Tile.from(color).gradient)
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
            )
    }
}

// MARK: - Status / Verdict Chip

struct StatusChip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.17), in: Capsule())
            .lineLimit(1)
    }
}

// MARK: - Adaptive Control Center Card Background

struct ControlCenterCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: UIStyle.cardRadius, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.065) : Color.white.opacity(0.62))
            )
            .overlay(
                RoundedRectangle(cornerRadius: UIStyle.cardRadius, style: .continuous)
                    .stroke(
                        scheme == .dark
                            ? LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom)
                            : LinearGradient(colors: [.black.opacity(0.08), .black.opacity(0.05)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.5
                    )
            )
            .shadow(color: scheme == .dark ? .clear : .black.opacity(0.045), radius: 2, x: 0, y: 1)
    }
}

extension View {
    func controlCenterCard() -> some View {
        modifier(ControlCenterCardModifier())
    }
}

// MARK: - macOS 26+ Liquid Glass Floating Panel Surface (with macOS 14–15 fallback)

struct FloatingGlassPanelModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(scheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10), lineWidth: 0.75)
            )
    }
}

extension View {
    func floatingGlassPanel(cornerRadius: CGFloat = UIStyle.panelRadius) -> some View {
        modifier(FloatingGlassPanelModifier(cornerRadius: cornerRadius))
    }
}

// MARK: - Active Segmented Pill Background (Liquid Glass on macOS 26+, elevated pill on 14–15)

struct ActiveSegmentPillBackground: View {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = UIStyle.tabPillRadius

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.86))
                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            fallback
        }
        #else
        fallback
        #endif
    }

    private var fallback: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(scheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.90))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06), lineWidth: 0.5)
            )
            .shadow(color: scheme == .dark ? .clear : .black.opacity(0.08), radius: 2, x: 0, y: 1)
    }
}

// MARK: - Reusable Hover Button Styles

/// Full-row interactive button style with concentric 8pt hover/press highlight.
struct HoverRowButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = {
            if configuration.isPressed {
                return scheme == .dark ? .white.opacity(0.14) : .black.opacity(0.10)
            }
            if isHovered {
                return scheme == .dark ? .white.opacity(0.085) : .black.opacity(0.055)
            }
            return .clear
        }()

        return configuration.label
            .background(
                RoundedRectangle(cornerRadius: UIStyle.rowRadius, style: .continuous)
                    .fill(fill)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
            )
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.11), value: isHovered)
    }
}

/// Pill / chip / footer button with subtle hover highlight and press scale.
struct HoverPillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    var isActive: Bool = false
    var isDestructive: Bool = false
    var restingFill: Bool = false
    var cornerRadius: CGFloat = 7
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let bg: Color = {
            if isDestructive {
                if configuration.isPressed { return .red.opacity(0.24) }
                if isHovered { return .red.opacity(0.14) }
                return .clear
            }
            if isActive {
                return UIStyle.accent.opacity(isHovered ? 0.24 : 0.17)
            }
            if configuration.isPressed {
                return scheme == .dark ? .white.opacity(0.15) : .black.opacity(0.11)
            }
            if isHovered {
                return scheme == .dark ? .white.opacity(0.10) : .black.opacity(0.065)
            }
            return restingFill ? (scheme == .dark ? .white.opacity(0.065) : .black.opacity(0.05)) : .clear
        }()

        let fg: Color = {
            if isDestructive && (isHovered || configuration.isPressed) { return .red }
            if isActive { return UIStyle.accent }
            return .primary
        }()

        return configuration.label
            .foregroundStyle(fg)
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(bg))
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.11), value: isHovered)
    }
}

// MARK: - Individual Keycap Badges (clear, spaced, adaptive dark/light)

struct KeycapBadges: View {
    @Environment(\.colorScheme) private var scheme
    let tokens: [String]
    var fontSize: CGFloat = 11

    var body: some View {
        HStack(spacing: 3.5) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                Text(token)
                    .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.86))
                    .frame(minWidth: fontSize + 9, minHeight: fontSize + 9)
                    .padding(.horizontal, token.count > 1 ? 5 : 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(scheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.82))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.13), lineWidth: 0.5)
                    )
                    .shadow(color: scheme == .dark ? .clear : .black.opacity(0.06), radius: 0.5, x: 0, y: 0.5)
                    .lineLimit(1)
            }
        }
    }
}
