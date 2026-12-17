import AppKit
import SwiftUI
import TokenBarCore

extension ProviderKind {
    func adaptiveRingColor(for scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.chatgpt, .dark): Color(red: 0.28, green: 0.86, blue: 0.65)
        case (.chatgpt, _): Color(red: 0.01, green: 0.56, blue: 0.39)
        case (.antigravity, .dark): Color(red: 0.40, green: 0.71, blue: 1.00)
        case (.antigravity, _): Color(red: 0.11, green: 0.44, blue: 0.90)
        case (.geminiWeb, .dark): Color(red: 0.70, green: 0.63, blue: 1.00)
        case (.geminiWeb, _): Color(red: 0.43, green: 0.33, blue: 0.85)
        case (.geminiLocal, .dark): Color(red: 0.32, green: 0.83, blue: 0.91)
        case (.geminiLocal, _): Color(red: 0.00, green: 0.51, blue: 0.63)
        }
    }

    var menuBarTint: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(adaptiveRingColor(for: dark ? .dark : .light))
        }
    }

    var shortSubtitle: String {
        switch self {
        case .chatgpt: "Codex / ChatGPT"
        case .antigravity: "Antigravity"
        case .geminiWeb: "gemini.google.com"
        case .geminiLocal: "Gemini CLI"
        }
    }

    var usagePortalURL: URL? {
        switch self {
        case .chatgpt: URL(string: "https://chatgpt.com/#settings/DataControls")
        case .antigravity: URL(string: "https://antigravity.google/")
        case .geminiWeb: URL(string: "https://gemini.google.com/usage")
        case .geminiLocal: URL(string: "https://aistudio.google.com/")
        }
    }
}

extension MenuBarDisplayStyle {
    var title: String {
        switch self {
        case .barsOnly: "微缩细条"
        case .barsAndPercent: "细条 + 百分比"
        case .iconOnly: "极简图标"
        }
    }
}

enum TokenBarPalette {
    static func relativeSyncText(from date: Date?, now: Date = .now) -> String {
        guard let date else { return "同步中" }
        let elapsed = Int(max(0, now.timeIntervalSince(date)))
        if elapsed < 20 { return "刚刚" }
        if elapsed < 60 { return "\(elapsed)秒前" }
        let minutes = elapsed / 60
        if minutes < 60 { return "\(minutes)分钟前" }
        let hours = minutes / 60
        return "\(hours)小时前"
    }
}

/// Real behind-window macOS visual effect blur — gives genuine Apple translucent glass
/// that refracts live wallpaper/windows underneath with zero heavy black fill or shadow.
struct BehindWindowBlurView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

struct AppleLiquidGlassBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var cornerRadius: CGFloat = 24
    var isEmphasized = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let dark = scheme == .dark
        let highlight = dark ? (isEmphasized ? 0.16 : 0.11) : (isEmphasized ? 0.52 : 0.39)
        ZStack {
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                BehindWindowBlurView(material: .popover, blendingMode: .behindWindow)
                    .clipShape(shape)
                shape.fill(LinearGradient(
                    colors: [.white.opacity(highlight), .white.opacity(dark ? 0.025 : 0.14),
                             .clear, .white.opacity(dark ? 0.045 : 0.16)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                shape.strokeBorder(.white.opacity(dark ? 0.07 : 0.22), lineWidth: 4)
                    .blur(radius: 3).clipShape(shape)
                shape.inset(by: 0.5).strokeBorder(LinearGradient(
                    colors: [.white.opacity(dark ? 0.44 : 0.94), .white.opacity(dark ? 0.08 : 0.26),
                             .white.opacity(dark ? 0.20 : 0.62)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ), lineWidth: 0.75)
            }
            shape.strokeBorder(
                contrast == .increased ? Color.primary : .black.opacity(dark ? 0.34 : 0.17),
                lineWidth: contrast == .increased ? 1 : 0.5
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct GlassSurfaceModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content.background {
            if reduceTransparency {
                shape.fill(Color(nsColor: .controlBackgroundColor))
            } else {
                shape.fill(.regularMaterial)
                shape.fill(.white.opacity(scheme == .dark ? 0.035 : 0.32))
            }
            shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.55 : 0.11), lineWidth: 0.5)
        }
    }
}

struct GlassDivider: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(.primary.opacity(contrast == .increased ? 0.50 : 0.16))
            .frame(height: 0.5)
            .accessibilityHidden(true)
    }
}

struct GlassBadge: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let text: String
    var tint: Color = .secondary
    var symbol: String?

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol).imageScale(.small).accessibilityHidden(true)
            }
            Text(text).lineLimit(1).monospacedDigit()
        }
        .font(.system(size: 11, weight: .medium))
        .glassForeground(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(tint.opacity(0.12), in: Capsule())
        .overlay {
            if contrast == .increased { Capsule().strokeBorder(.primary, lineWidth: 0.75) }
        }
    }
}

private struct GlassForeground: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let tint: Color

    func body(content: Content) -> some View {
        let foreground = scheme == .light ? tint.mix(with: .black, by: 0.24) : tint
        content.foregroundStyle(contrast == .increased ? Color.primary : foreground)
    }
}

extension View {
    func glassForeground(_ tint: Color) -> some View {
        modifier(GlassForeground(tint: tint))
    }

    func appleGlassCard(cornerRadius: CGFloat = 14) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius))
    }
}

/// Keep the button's hit target stationary as its label depresses.
struct GlassControlStyle: ButtonStyle {
    enum Kind { case icon, pill, bordered, prominent, surface, pillRow }
    let kind: Kind

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let active = enabled && hovered
        let surface = kind == .surface || kind == .pillRow
        let prominent = kind == .prominent
        let shape = RoundedRectangle(cornerRadius: kind == .surface ? 12 : 40, style: .continuous)
        let strength = pressed ? 0.15 : (active ? 0.085 : 0)
        let foreground: Color = prominent ? .white : (configuration.role == .destructive ? .red : .primary)
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, surface || kind == .icon ? 0 : 10)
            .frame(minWidth: kind == .icon ? 28 : nil, minHeight: surface ? nil : 27)
            .background {
                if prominent {
                    shape.fill(Color.accentColor)
                    shape.fill(.black.opacity(strength))
                } else {
                    shape.fill(.primary.opacity(strength + (kind == .bordered ? 0.065 : 0)))
                }
                if contrast == .increased && (active || kind == .bordered || prominent) {
                    shape.strokeBorder(Color.primary, lineWidth: 1)
                }
            }
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(pressed && !reduceMotion ? (surface ? 0.988 : 0.95) : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: active)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78), value: pressed)
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

extension ButtonStyle where Self == GlassControlStyle {
    static var glassIcon: Self { Self(kind: .icon) }
    static var glassPill: Self { Self(kind: .pill) }
    static var glassBordered: Self { Self(kind: .bordered) }
    static var glassProminent: Self { Self(kind: .prominent) }
    static var glassSurface: Self { Self(kind: .surface) }
    static var glassPillRow: Self { Self(kind: .pillRow) }
}
