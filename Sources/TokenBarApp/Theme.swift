import AppKit
import SwiftUI
import TokenBarCore

extension ProviderKind {
    var accentColor: Color {
        switch self {
        case .chatgpt: Color(nsColor: .systemGreen)
        case .antigravity: Color(nsColor: .systemBlue)
        case .geminiWeb: Color(nsColor: .systemIndigo)
        case .geminiLocal: Color(nsColor: .systemCyan)
        }
    }

    func adaptiveRingColor(for scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.chatgpt, .dark): Color(red: 0.22, green: 0.88, blue: 0.54)
        case (.chatgpt, _): Color(red: 0.08, green: 0.68, blue: 0.42)
        case (.antigravity, .dark): Color(red: 0.38, green: 0.72, blue: 1.0)
        case (.antigravity, _): Color(red: 0.16, green: 0.50, blue: 0.96)
        case (.geminiWeb, .dark): Color(red: 0.58, green: 0.54, blue: 1.0)
        case (.geminiWeb, _): Color(red: 0.36, green: 0.34, blue: 0.92)
        case (.geminiLocal, .dark): Color(red: 0.28, green: 0.84, blue: 0.96)
        case (.geminiLocal, _): Color(red: 0.08, green: 0.62, blue: 0.82)
        }
    }

    var symbolName: String {
        switch self {
        case .chatgpt: "circle.hexagongrid.fill"
        case .antigravity: "atom"
        case .geminiWeb: "globe"
        case .geminiLocal: "sparkles"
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
    static func barColor(for window: QuotaWindow, provider: ProviderKind) -> Color {
        if window.isLimitReached || window.remainingPercent < 15 {
            return Color(nsColor: .systemRed)
        }
        if window.remainingPercent < 35 {
            return Color(nsColor: .systemOrange)
        }
        switch provider {
        case .chatgpt:
            return Color(nsColor: .systemGreen)
        case .antigravity:
            return window.id.lowercased().hasPrefix("3p") ? Color(nsColor: .systemTeal) : Color(nsColor: .systemBlue)
        case .geminiWeb:
            return Color(nsColor: .systemIndigo)
        case .geminiLocal:
            return window.id == "flash" ? Color(nsColor: .systemCyan) : Color(nsColor: .systemBlue)
        }
    }

    static func barNSColor(for remainingPercent: Double?, provider: ProviderKind) -> NSColor {
        guard let remaining = remainingPercent else {
            return NSColor.tertiaryLabelColor
        }
        if remaining < 15 { return .systemRed }
        if remaining < 35 { return .systemOrange }
        switch provider {
        case .chatgpt: return .systemGreen
        case .antigravity: return .systemBlue
        case .geminiWeb: return .systemIndigo
        case .geminiLocal: return .systemCyan
        }
    }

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
    var material: NSVisualEffectView.Material = .hudWindow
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

/// Pure Apple Liquid Glass surface: live frosted blur + top-edge specular catch-light + hairline glass rim.
/// Intentionally has ZERO opaque black backing and ZERO heavy drop shadow.
struct AppleLiquidGlassBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 24
    var isEmphasized: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            BehindWindowBlurView(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(shape)

            // Whisper-light refractive glaze from top edge
            shape
                .fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(isEmphasized ? 0.14 : 0.09), Color.white.opacity(0.02), Color.clear]
                            : [Color.white.opacity(isEmphasized ? 0.42 : 0.30), Color.white.opacity(0.08), Color.white.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            // Specular inner rim highlight (Apple glass bezel)
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(isEmphasized ? 0.44 : 0.32), Color.white.opacity(0.09), Color.white.opacity(0.18)]
                            : [Color.white.opacity(0.85), Color.white.opacity(0.28), Color.white.opacity(0.45)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )

            // Crisp hairline definition so the glass stays legible against any wallpaper
            shape
                .stroke(
                    colorScheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.08),
                    lineWidth: 0.5
                )
        }
    }
}

struct GlassSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var isInteractive: Bool = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.primary.opacity(isInteractive ? 0.035 : 0.015))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.24),
                                        Color.primary.opacity(0.07)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.6
                            )
                    }
            }
    }
}

extension View {
    func appleGlassCard(cornerRadius: CGFloat = 14, isInteractive: Bool = false) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius, isInteractive: isInteractive))
    }
}
