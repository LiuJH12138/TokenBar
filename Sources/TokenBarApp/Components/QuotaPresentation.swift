import SwiftUI
import TokenBarCore

extension ProviderSnapshot {
    var compactPlanTitle: String? {
        guard var title = planTitle?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        for prefix in ["ChatGPT ", "反重力 · "] where title.hasPrefix(prefix) {
            title.removeFirst(prefix.count)
        }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }
}

/// A server limit overrides reported usage. An absent reading has no numeric value.
struct QuotaPresentation {
    let window: QuotaWindow?
    let status: ProviderAuthStatus?

    init(_ window: QuotaWindow) {
        self.window = window
        status = .connected
    }

    init(snapshot: ProviderSnapshot?) {
        status = snapshot?.status
        window = status == .connected ? snapshot?.primaryWindow : nil
    }

    var remaining: Double? { window?.effectiveRemainingPercent }
    var isDepleted: Bool { window?.isDepleted == true }
    var fillFraction: Double { (remaining ?? 0) / 100 }

    var number: String? {
        guard let remaining else { return nil }
        return remaining > 0 && remaining < 0.5 ? "<1" : String(Int(remaining.rounded()))
    }

    var percentText: String { number.map { "\($0)%" } ?? "—" }

    var summary: String {
        switch status {
        case .needsAuth: return "待登录"
        case .degraded: return "受限"
        case .error: return "同步失败"
        case .connected, nil:
            if isDepleted { return "已用尽，剩余 0%" }
            return remaining == nil ? "暂无额度数据" : "剩余 \(percentText)"
        }
    }

    private var statusColor: NSColor? {
        switch status {
        case .needsAuth, .degraded: return .systemOrange
        case .error: return .systemRed
        case .connected, nil:
            guard let remaining else { return .secondaryLabelColor }
            if remaining < 15 { return .systemRed }
            if remaining < 35 { return .systemOrange }
            return nil
        }
    }

    func tint(for provider: ProviderKind, scheme: ColorScheme) -> Color {
        if let statusColor { return Color(nsColor: statusColor) }
        if provider == .antigravity, window?.id.lowercased().hasPrefix("3p") == true {
            return Color(nsColor: .systemTeal)
        }
        if provider == .geminiLocal, window?.id != "flash" { return Color(nsColor: .systemBlue) }
        return provider.adaptiveRingColor(for: scheme)
    }

    func menuBarColor(for provider: ProviderKind) -> NSColor {
        statusColor ?? NSColor(provider.accentColor)
    }
}

struct ModelChipRow: View {
    let models: ArraySlice<ModelAvailability>

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(models) { item in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(item.available ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                            .frame(width: 4.5, height: 4.5)
                        Text(item.modelName)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.75))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(item.modelName)
                    .accessibilityValue(item.available ? "可用" : "已用尽")
                }
            }
        }
    }
}
