import AppKit
import SwiftUI
import TokenBarCore

struct ProviderCardView: View {
    let coordinator: QuotaCoordinator
    let snapshot: ProviderSnapshot
    let now: Date
    let isExpanded: Bool
    let isRecommended: Bool
    let onToggleExpand: () -> Void
    let onRefresh: () -> Void
    let onOpenWebLogin: () -> Void
    let onOpenSettings: () -> Void

    @State private var isHovered = false

    private var primaryPace: PaceStatus {
        snapshot.primaryWindow?.paceStatus(now: now) ?? .unknown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerRow

            switch snapshot.status {
            case .connected:
                if snapshot.windows.isEmpty {
                    Text(snapshot.statusMessage ?? "在限额范围内")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    windowsList
                }
            case .needsAuth, .degraded, .error:
                statusCalloutView
            }

            if isExpanded {
                expandedDetailsView
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .appleGlassCard(cornerRadius: 13, isInteractive: isHovered)
        .overlay {
            if isRecommended && snapshot.status == .connected {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(snapshot.provider.accentColor.opacity(0.38), lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                onToggleExpand()
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(snapshot.provider.accentColor.opacity(0.13))
                    .frame(width: 26, height: 26)
                ProviderBrandIcon(provider: snapshot.provider, size: 14)
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(snapshot.provider.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                if let plan = compactPlan {
                    Text(plan)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            attentionBadge

            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                .opacity(isHovered || isExpanded ? 0.85 : 0.35)
        }
    }

    private var compactPlan: String? {
        guard let plan = snapshot.planTitle, !plan.isEmpty else { return nil }
        let clean = plan
            .replacingOccurrences(of: "ChatGPT ", with: "")
            .replacingOccurrences(of: "反重力 · ", with: "")
        return clean.isEmpty ? nil : clean
    }

    /// Only surface a status pill when action or urgency actually exists — silence means healthy.
    @ViewBuilder
    private var attentionBadge: some View {
        switch snapshot.status {
        case .connected:
            switch primaryPace {
            case .expiringUnused:
                pill(text: "快重置", color: Color(nsColor: .systemOrange))
            case .burningFast:
                pill(text: "偏快", color: Color(nsColor: .systemOrange))
            case .exhausted:
                pill(text: "已用尽", color: Color(nsColor: .systemRed))
            case .comfortable, .onTrack, .unknown:
                EmptyView()
            }
        case .needsAuth:
            pill(text: "待登录", color: Color(nsColor: .systemOrange))
        case .degraded:
            pill(text: "受限", color: Color(nsColor: .systemOrange))
        case .error:
            pill(text: "异常", color: Color(nsColor: .systemRed))
        }
    }

    private func pill(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14), in: Capsule())
            .lineLimit(1)
    }

    private var windowsList: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(snapshot.windows) { window in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(window.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.78))
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text("\(Int(window.remainingPercent.rounded()))%")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.primary)

                        Text(window.formattedCompactCountdown(now: now))
                            .font(.system(size: 10.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .frame(minWidth: 44, alignment: .trailing)
                            .lineLimit(1)
                    }

                    QuotaProgressBar(window: window, provider: snapshot.provider, now: now)
                }
            }
        }
    }

    private var statusCalloutView: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let message = snapshot.statusMessage {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                switch snapshot.provider {
                case .geminiWeb:
                    Button("登录 Google") { onOpenWebLogin() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                case .antigravity:
                    Button("重新检测") { onRefresh() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button("设置") { onOpenSettings() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                case .geminiLocal:
                    Button("配置凭证") { onOpenSettings() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                case .chatgpt:
                    Button("重新检测") { onRefresh() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Spacer()
            }
        }
    }

    private var expandedDetailsView: some View {
        let primaryRate = snapshot.primaryWindow.flatMap {
            coordinator.burnMetrics(for: snapshot.provider, window: $0, now: now).formattedBurnRate
        }
        return VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.45)

            if let account = snapshot.accountLabel, !account.isEmpty {
                detailRow(label: "账号", value: account)
            }

            if let primary = snapshot.primaryWindow, let resetClock = primary.formattedResetClock() {
                detailRow(label: "重置", value: resetClock)
            }

            if let primaryRate {
                detailRow(label: "速率", value: primaryRate)
            }

            if let credit = snapshot.creditBalance, !credit.isEmpty, credit != "0" {
                detailRow(label: "附加额度", value: credit)
            }

            if !snapshot.modelStatuses.isEmpty {
                FlowChipRow(models: Array(snapshot.modelStatuses.prefix(6)))
                    .padding(.top, 1)
            }

            HStack(spacing: 10) {
                Button { onRefresh() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("刷新")

                Spacer()

                if snapshot.provider == .geminiWeb {
                    Button { onOpenWebLogin() } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(snapshot.provider.accentColor)
                    .help("打开网页用量页")
                } else if let url = snapshot.provider.usagePortalURL {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(snapshot.provider.accentColor)
                    .help("打开官网")
                }
            }
            .padding(.top, 2)
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.84))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private struct FlowChipRow: View {
    let models: [ModelAvailability]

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
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                }
            }
        }
    }
}
