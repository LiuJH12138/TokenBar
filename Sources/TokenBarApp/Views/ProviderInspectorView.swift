import AppKit
import SwiftUI
import TokenBarCore

private enum InspectorMetricMode: String, CaseIterable {
    case remaining
    case burnRate

    var title: String { self == .remaining ? "%" : "速率" }

    var helpText: String {
        switch self {
        case .remaining: "剩余百分比与重置时间"
        case .burnRate: "消耗速率 (%/h) 与重置预估"
        }
    }
}

struct ProviderInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let coordinator: QuotaCoordinator
    let provider: ProviderKind
    let onRefresh: () -> Void
    let onOpenSettings: () -> Void
    let onOpenWebLogin: () -> Void
    let onContentSizeChange: () -> Void

    @Namespace private var metricSelection
    @State private var metricMode: InspectorMetricMode = .remaining
    @State private var history = InspectorHistory()

    private var snapshot: ProviderSnapshot? { coordinator.snapshots[provider] }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = max(context.date, snapshot?.fetchedAt ?? context.date)
            let summary = history.summary(for: provider, coordinator: coordinator, now: now)
            let middle = contentSection(now: now, summary: summary)

            VStack(alignment: .leading, spacing: 14) {
                headerSection(now: now)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .vertical) {
                    middle.fixedSize(horizontal: false, vertical: true)
                    ScrollView(.vertical) { middle }
                }

                VStack(spacing: 8) {
                    GlassDivider()
                    ProviderActions(provider: provider, onRefresh: onRefresh,
                                    onOpenWebLogin: onOpenWebLogin, onOpenSettings: onOpenSettings)
                        .padding(.horizontal, -6)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 19)
            .padding(.top, 17)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            .background {
                AppleLiquidGlassBackground(cornerRadius: 23, isEmphasized: true)
            }
        }
        .padding(2)
        .onChange(of: ContentLayout(snapshot: snapshot)) { _, _ in onContentSizeChange() }
    }

    // Only structural changes can alter the panel's fitting height.
    private struct ContentLayout: Equatable {
        let status: ProviderAuthStatus?
        let message: String?
        let windows: Int
        let hasModels: Bool
        let hasAccount: Bool
        let plan: String?

        init(snapshot: ProviderSnapshot?) {
            status = snapshot?.status
            windows = snapshot?.windows.count ?? 0
            message = status == .connected && windows > 0 ? nil : snapshot?.statusMessage
            hasModels = snapshot?.modelStatuses.isEmpty == false
            hasAccount = snapshot?.accountLabel?.isEmpty == false
            plan = snapshot?.compactPlanTitle
        }
    }

    private func contentSection(now: Date, summary: ProviderUsageSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let snapshot {
                switch snapshot.status {
                case .connected:
                    if snapshot.windows.isEmpty {
                        Text(snapshot.statusMessage ?? "在限额范围内")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 4)
                    } else {
                        windowsSection(snapshot: snapshot, now: now)
                    }
                case .degraded:
                    issueCallout(snapshot: snapshot)
                    if !snapshot.windows.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            GlassBadge(text: "缓存快照 · \(snapshot.fetchedAt.formatted(date: .abbreviated, time: .standard))",
                                       tint: .orange, symbol: "clock")
                            windowsSection(snapshot: snapshot, now: now)
                        }
                    }
                case .needsAuth, .error:
                    issueCallout(snapshot: snapshot)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(provider.displayName)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            InspectorUsageChart(provider: provider, summary: summary, now: now)

            if let models = snapshot?.modelStatuses, !models.isEmpty {
                ModelChipRow(models: models)
            }
        }
    }

    // MARK: - Header

    private func headerSection(now: Date) -> some View {
        let quota = QuotaPresentation(snapshot: snapshot)
        let tint = provider.adaptiveRingColor(for: colorScheme)
        return HStack(spacing: 11) {
            ProviderBadge(provider: provider, size: 46)

            VStack(alignment: .leading, spacing: 4) {
                let title = Text(provider.displayName).font(.system(size: 16, weight: .semibold))
                if let plan = snapshot?.compactPlanTitle {
                    let badge = GlassBadge(text: plan, tint: tint).help(plan)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 7) { title; badge }.fixedSize()
                        VStack(alignment: .leading, spacing: 4) { title; badge }
                    }
                } else {
                    title
                }
                if let account = snapshot?.accountLabel, !account.isEmpty {
                    Text(account)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(account)
                }
                Text(syncText(now: now) + (quota.isPartiallyDepleted ? " · 部分用尽" : ""))
                    .font(.system(size: 11.5))
                    .glassForeground(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            VStack(spacing: 4) {
                if quota.remaining != nil {
                    Text(quota.percentText)
                        .font(.system(size: 33, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: quota.number)
                        .glassForeground(quota.tint(for: provider, scheme: colorScheme))
                        .accessibilityLabel("主额度，\(quota.summary)")
                } else if let snapshot {
                    GlassBadge(text: quota.summary, tint: quota.tint(for: snapshot.provider, scheme: colorScheme))
                }
                if snapshot?.windows.isEmpty == false {
                    metricPicker
                }
            }
            .fixedSize()
        }
    }

    private func syncText(now: Date) -> String {
        guard let snapshot else { return provider.shortSubtitle }
        let time = TokenBarPalette.relativeSyncText(from: snapshot.fetchedAt, now: now)
        switch snapshot.status {
        case .connected: return "\(time)同步"
        case .degraded where !snapshot.windows.isEmpty: return "\(time)的缓存"
        default: return "\(time)检查"
        }
    }

    private var metricPicker: some View {
        HStack(spacing: 0) {
            ForEach(InspectorMetricMode.allCases, id: \.self) { mode in
                let selected = mode == metricMode
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86)) {
                        metricMode = mode
                    }
                } label: {
                    Text(mode.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(selected ? Color.primary : .secondary)
                        .frame(width: 40, height: 21)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                                    .matchedGeometryEffect(id: "metric", in: metricSelection)
                            }
                        }
                }
                .buttonStyle(.glassPillRow)
                .accessibilityLabel(mode.helpText)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(mode.helpText)
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.075), in: Capsule())
    }

    // MARK: - Quota windows

    private func windowsSection(snapshot: ProviderSnapshot, now: Date) -> some View {
        VStack(spacing: 4) {
            ForEach(snapshot.windows) { window in
                let metrics = window.isDepleted || !window.hasValidUsage
                    ? WindowBurnMetrics()
                    : coordinator.burnMetrics(for: provider, window: window, now: now)
                windowRow(window: window, metrics: metrics, now: now)
            }
        }
    }

    private func windowRow(window: QuotaWindow, metrics: WindowBurnMetrics, now: Date) -> some View {
        let quota = QuotaPresentation(window)
        let barTint = quota.tint(for: provider, scheme: colorScheme)
        let tooltip = rowTooltip(window: window, metrics: metrics, now: now)

        let showRate = metricMode == .burnRate && !quota.isDepleted
        let value = showRate ? (metrics.formattedBurnRate ?? "— %/h") : quota.percentText
        let tint = showRate ? rateColor(metrics: metrics, window: window, now: now) : barTint

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle().fill(barTint).frame(width: 6, height: 6)
                Text(window.label)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(value)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .glassForeground(tint)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: value)
                    .fixedSize()
                GlassBadge(text: rightColumnText(window: window, metrics: metrics, now: now),
                           tint: rightColumnColor(window: window, metrics: metrics, now: now))
                    .fixedSize()
            }
            QuotaProgressBar(window: window, provider: provider, now: now)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .modifier(InspectorRowHighlight())
        .padding(.horizontal, -6)
        .help("\(window.label)\n\(tooltip)")
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(window.label)
        .accessibilityValue(tooltip)
    }

    private func rightColumnText(window: QuotaWindow, metrics: WindowBurnMetrics, now: Date) -> String {
        if window.isDepleted { return "已用尽" }
        guard let remaining = window.effectiveRemainingPercent else { return "—" }
        if metricMode == .burnRate, let resetAt = window.resetAt {
            if let hours = metrics.estimatedHoursUntilExhausted,
               hours * 3600 < resetAt.timeIntervalSince(now),
               hours > 0 {
                return hours < 1
                    ? "~\(max(1, Int((hours * 60).rounded())))m"
                    : String(format: "~%.1fh", hours)
            }
            if let projected = metrics.projectedRemainingAtReset {
                return "→ \(Int(projected.rounded()))%"
            }
        }
        if let clock = window.formattedResetClock(now: now) {
            return clock
        }
        return remaining >= 99.5 ? "满额" : "—"
    }

    private func rightColumnColor(window: QuotaWindow, metrics: WindowBurnMetrics, now: Date) -> Color {
        if window.isDepleted { return Color(nsColor: .systemRed) }
        if metricMode == .burnRate,
           let resetAt = window.resetAt,
           let hours = metrics.estimatedHoursUntilExhausted,
           hours * 3600 < resetAt.timeIntervalSince(now) {
            return Color(nsColor: .systemOrange)
        }
        return .secondary
    }

    private func rateColor(metrics: WindowBurnMetrics, window: QuotaWindow, now: Date) -> Color {
        guard metrics.formattedBurnRate != nil else { return .secondary }
        if let remaining = window.effectiveRemainingPercent, remaining < 15 {
            return Color(nsColor: .systemRed)
        }
        if let hours = metrics.estimatedHoursUntilExhausted,
           let resetAt = window.resetAt,
           hours * 3600 < resetAt.timeIntervalSince(now) {
            return Color(nsColor: .systemOrange)
        }
        return Color(nsColor: .systemGreen)
    }

    private func rowTooltip(window: QuotaWindow, metrics: WindowBurnMetrics, now: Date) -> String {
        var lines = [QuotaPresentation(window).summary]
        if let rate = metrics.formattedBurnRate {
            lines.append("速率：\(rate)\(metrics.isWindowAverage ? "（周期均值）" : "")")
        } else if metricMode == .burnRate && !window.isDepleted {
            lines.append("暂无速率数据")
        }
        if !window.isDepleted, let proj = metrics.formattedProjection(window: window, now: now) {
            lines.append("预估：\(proj)")
        }
        if let clock = window.formattedResetClock(now: now) {
            lines.append("重置：\(clock)（\(window.formattedCompactCountdown(now: now))）")
        }
        return lines.joined(separator: "\n")
    }

    private func issueCallout(snapshot: ProviderSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let message = snapshot.statusMessage {
                Text(message)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("重新检测", action: onRefresh)
                    .buttonStyle(.glassProminent)
                if provider == .geminiWeb {
                    Button("检查登录页", action: onOpenWebLogin)
                        .buttonStyle(.glassBordered)
                } else {
                    Button("订阅源设置", action: onOpenSettings)
                        .buttonStyle(.glassBordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct InspectorRowHighlight: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(Color.primary.opacity(hovered ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 8))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
            .onHover { hovered = $0 }
    }
}

/// The current hour and rolling cutoff advance even without a new snapshot.
@MainActor
private final class InspectorHistory {
    private var cached: (provider: ProviderKind, version: Int, tick: TimeInterval, summary: ProviderUsageSummary)?

    func summary(for provider: ProviderKind, coordinator: QuotaCoordinator, now: Date) -> ProviderUsageSummary {
        let version = coordinator.historyVersion
        let tick = floor(now.timeIntervalSinceReferenceDate / 30)
        if let cached, cached.provider == provider, cached.version == version, cached.tick == tick {
            return cached.summary
        }
        let summary = coordinator.usageSummary(for: provider, now: now)
        cached = (provider, version, tick, summary)
        return summary
    }
}
