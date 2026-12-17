import SwiftUI
import TokenBarCore

struct ProviderCardView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    private var tint: Color { snapshot.provider.adaptiveRingColor(for: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onToggleExpand) { headerRow }
                .buttonStyle(.glassSurface)
                .accessibilityValue(isExpanded ? "已展开" : "已折叠")
                .accessibilityHint(isExpanded ? "收起详情" : "展开详情")
                .onHover { isHovered = $0 }

            switch snapshot.status {
            case .connected:
                if snapshot.windows.isEmpty {
                    Text(snapshot.statusMessage ?? "在限额范围内")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    windowsList
                }
            case .needsAuth, .degraded, .error:
                statusCalloutView
            }

            if isExpanded {
                expandedDetailsView
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -5)))
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
        .appleGlassCard(cornerRadius: 17)
        .overlay {
            if isRecommended && snapshot.status == .connected {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(tint.opacity(0.42), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.88), value: isExpanded)
    }

    private var headerRow: some View {
        let quota = QuotaPresentation(snapshot: snapshot)
        let recentReset = coordinator.recentResetEvents.contains {
            $0.provider == snapshot.provider && now.timeIntervalSince($0.detectedAt) < 1800
        }
        return HStack(spacing: 10) {
            QuotaRingView(provider: snapshot.provider, quota: quota,
                          isHovered: isHovered, hasRecentReset: recentReset, diameter: 26)

            VStack(alignment: .leading, spacing: 4) {
                Text(snapshot.provider.displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if let plan = snapshot.compactPlanTitle {
                        GlassBadge(text: plan, tint: tint).help(plan)
                    }
                    attentionBadge.fixedSize()
                }
            }

            Spacer(minLength: 0)

            if snapshot.status == .connected {
                Text(quota.percentText)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: quota.number)
                    .glassForeground(quota.tint(for: snapshot.provider, scheme: scheme))
                    .fixedSize()
                    .accessibilityLabel(quota.isDepleted ? "最低余量 0%" : quota.summary)
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                .accessibilityHidden(true)
        }
    }

    /// Healthy windows need no extra label.
    @ViewBuilder
    private var attentionBadge: some View {
        switch snapshot.status {
        case .connected:
            switch snapshot.primaryWindow?.paceStatus(now: now) ?? .unknown {
            case .expiringUnused:
                GlassBadge(text: "快重置", tint: .orange)
            case .burningFast:
                GlassBadge(text: "偏快", tint: .orange)
            case .exhausted:
                if snapshot.hasAnyAvailablePool {
                    GlassBadge(text: "部分用尽", tint: .orange)
                } else {
                    GlassBadge(text: "已用尽", tint: .red)
                }
            case .comfortable, .onTrack, .unknown:
                EmptyView()
            }
        case .needsAuth:
            GlassBadge(text: "待登录", tint: .orange)
        case .degraded:
            GlassBadge(text: "受限", tint: .orange)
        case .error:
            GlassBadge(text: "异常", tint: .red)
        }
    }

    private var windowsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(snapshot.windows) { window in
                let quota = QuotaPresentation(window)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(window.label)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(window.label)
                        Spacer(minLength: 0)
                        Text(quota.percentText)
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .glassForeground(quota.isDepleted ? .red : .primary)
                            .fixedSize()
                        Label(window.formattedCompactCountdown(now: now), systemImage: "clock")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .glassForeground(.secondary)
                            .lineLimit(1)
                            .frame(minWidth: 54, alignment: .trailing)
                            .help(window.formattedCountdown(now: now))
                    }
                    QuotaProgressBar(window: window, provider: snapshot.provider, now: now)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(window.label)
                .accessibilityValue("\(quota.summary)，\(window.formattedCountdown(now: now))")
            }
        }
    }

    private var statusCalloutView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = snapshot.statusMessage {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if snapshot.status == .degraded, !snapshot.windows.isEmpty {
                GlassBadge(text: "缓存快照 · \(snapshot.fetchedAt.formatted(date: .abbreviated, time: .standard))",
                           tint: .orange, symbol: "clock")
                if isExpanded { windowsList }
            }

            HStack(spacing: 6) {
                switch snapshot.provider {
                case .geminiWeb:
                    Button("登录 Google", action: onOpenWebLogin).buttonStyle(.glassProminent)
                case .antigravity:
                    Button("重新检测", action: onRefresh).buttonStyle(.glassBordered)
                    Button("设置", action: onOpenSettings).buttonStyle(.glassPill)
                case .geminiLocal:
                    Button("配置凭证", action: onOpenSettings).buttonStyle(.glassBordered)
                case .chatgpt:
                    Button("重新检测", action: onRefresh).buttonStyle(.glassBordered)
                }
            }
        }
    }

    private var expandedDetailsView: some View {
        VStack(alignment: .leading, spacing: 8) {
            GlassDivider()
            if let account = snapshot.accountLabel, !account.isEmpty {
                detailRow(label: "账号", value: account)
            }
            if let primary = snapshot.primaryWindow, snapshot.status == .connected {
                if let resetClock = primary.formattedResetClock(now: now) {
                    detailRow(label: "重置", value: resetClock)
                }
                if !primary.isDepleted,
                   let rate = coordinator.burnMetrics(for: snapshot.provider, window: primary, now: now).formattedBurnRate {
                    detailRow(label: "速率", value: rate)
                }
            }
            if let credit = snapshot.creditBalance, !credit.isEmpty, credit != "0" {
                detailRow(label: "附加额度", value: credit)
            }
            if !snapshot.modelStatuses.isEmpty {
                ModelChipRow(models: snapshot.modelStatuses)
            }
            ProviderActions(provider: snapshot.provider, onRefresh: onRefresh,
                            onOpenWebLogin: onOpenWebLogin, onOpenSettings: onOpenSettings)
                .padding(.horizontal, -6)
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
        }
        .font(.system(size: 11.5, weight: .medium))
    }
}
