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
    let isPartiallyDepleted: Bool

    init(_ window: QuotaWindow) {
        self.window = window
        status = .connected
        isPartiallyDepleted = false
    }

    init(snapshot: ProviderSnapshot?) {
        status = snapshot?.status
        window = status == .connected ? snapshot?.primaryWindow : nil
        isPartiallyDepleted = window?.isDepleted == true && snapshot?.hasAnyAvailablePool == true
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
            if isPartiallyDepleted { return "部分用尽，最低余量 0%" }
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
        if provider == .geminiLocal, window?.id == "pro" {
            return provider.adaptiveRingColor(for: scheme).mix(with: .blue, by: 0.32)
        }
        return provider.adaptiveRingColor(for: scheme)
    }

    func menuBarColor(for provider: ProviderKind) -> NSColor {
        statusColor ?? provider.menuBarTint
    }
}

struct ModelChipRow: View {
    let models: [ModelAvailability]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 6) {
                ForEach(models) { item in
                    let status = item.available ? "可用" : "已用尽"
                    HStack(spacing: 4) {
                        Image(systemName: item.available ? "checkmark.circle.fill" : "minus.circle.fill")
                            .foregroundStyle(item.available ? Color.green : .orange)
                        Text(item.modelName)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(item.modelName)
                    .accessibilityValue(status)
                    .help("\(item.modelName) · \(status)")
                }
            }
        }
    }
}

struct ProviderActions: View {
    let provider: ProviderKind
    let onRefresh: () -> Void
    let onOpenWebLogin: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button("刷新", systemImage: "arrow.clockwise", action: onRefresh)
            if provider == .geminiWeb {
                Button("官网", systemImage: "arrow.up.right", action: onOpenWebLogin)
                    .accessibilityLabel("打开 Gemini 用量页")
                    .help("打开 Gemini 用量页")
            } else if let url = provider.usagePortalURL {
                Button("官网", systemImage: "arrow.up.right") { NSWorkspace.shared.open(url) }
                    .help(url.absoluteString)
            }
            Spacer(minLength: 0)
            Button("设置", systemImage: "gearshape", action: onOpenSettings)
                .accessibilityLabel("订阅源设置")
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.glassPill)
    }
}
