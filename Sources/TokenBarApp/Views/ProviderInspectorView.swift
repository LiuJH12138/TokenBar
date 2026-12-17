import AppKit
import SwiftUI
import TokenBarCore

private enum InspectorMetricMode: String, CaseIterable {
    case remaining
    case burnRate

    var symbol: String {
        switch self {
        case .remaining: "percent"
        case .burnRate: "flame"
        }
    }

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

    @State private var metricMode: InspectorMetricMode = .burnRate
    @State private var history = InspectorHistory()

    private var snapshot: ProviderSnapshot? {
        coordinator.snapshots[provider]
    }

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

                footerToolbar
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .background {
                AppleLiquidGlassBackground(cornerRadius: 18, isEmphasized: true)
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

        init(snapshot: ProviderSnapshot?) {
            status = snapshot?.status
            windows = snapshot?.windows.count ?? 0
            message = status == .connected && windows > 0 ? nil : snapshot?.statusMessage
            hasModels = snapshot?.modelStatuses.isEmpty == false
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
                            Text("缓存快照 · \(snapshot.fetchedAt.formatted(date: .omitted, time: .shortened))")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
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

            InspectorUsageChart(provider: provider, summary: summary)

            if let models = snapshot?.modelStatuses, !models.isEmpty {
                ModelChipRow(models: models.prefix(8))
            }
        }
    }

    // MARK: - Header

    private func headerSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ProviderBrandIcon(provider: provider, size: 16)

                Text(provider.displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    ForEach(InspectorMetricMode.allCases, id: \.self) { mode in
                        Button {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.85)) {
                                metricMode = mode
                            }
                        } label: {
                            Image(systemName: mode.symbol)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(metricMode == mode ? Color.primary : Color.secondary)
                                .frame(width: 24, height: 20)
                                .background(
                                    metricMode == mode ? Color.primary.opacity(0.11) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(mode.helpText)
                        .accessibilityAddTraits(metricMode == mode ? .isSelected : [])
                        .help(mode.helpText)
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            }

            HStack(spacing: 8) {
                Text(snapshot?.compactPlanTitle ?? provider.shortSubtitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if let account = snapshot?.accountLabel, !account.isEmpty {
                    Text(account)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if let fetched = snapshot?.fetchedAt {
                    Text(TokenBarPalette.relativeSyncText(from: fetched, now: now))
                        .font(.system(size: 10.5))
                        .glassForeground(.secondary)
                }
            }
        }
    }

    // MARK: - Windows Grid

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

        return HStack(spacing: 8) {
            Circle()
                .fill(barTint)
                .frame(width: 6, height: 6)

            Text(window.label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary.opacity(0.90))
                .lineLimit(1)
                .layoutPriority(1)

            Spacer(minLength: 4)

            QuotaProgressBar(window: window, provider: provider, now: now, compact: true)
                .frame(width: 60, height: 10)

            Group {
                if metricMode == .burnRate, let rateText = metrics.formattedBurnRate {
                    Text(rateText)
                        .glassForeground(rateColor(metrics: metrics, window: window, now: now))
                } else {
                    Text(quota.percentText)
                        .glassForeground(barTint)
                }
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.84)
            .frame(width: 55, alignment: .trailing)

            Text(rightColumnText(window: window, metrics: metrics, now: now))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .glassForeground(rightColumnColor(window: window, metrics: metrics, now: now))
                .lineLimit(1)
                .frame(width: 68, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .modifier(InspectorRowHighlight())
        .padding(.horizontal, -6)
        .help(tooltip)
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
        if let clock = window.formattedCompactResetClock(now: now) {
            return clock
        }
        return remaining >= 99.5 ? "满额" : "—"
    }

    private func rightColumnColor(window: QuotaWindow, metrics: WindowBurnMetrics, now: Date) -> Color {
        if metricMode == .burnRate,
           let resetAt = window.resetAt,
           let hours = metrics.estimatedHoursUntilExhausted,
           hours * 3600 < resetAt.timeIntervalSince(now) {
            return Color(nsColor: .systemOrange)
        }
        return .secondary
    }

    private func rateColor(metrics: WindowBurnMetrics, window: QuotaWindow, now: Date) -> Color {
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
        VStack(alignment: .leading, spacing: 8) {
            if let message = snapshot.statusMessage {
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if provider == .geminiWeb {
                    Button("重新刷新") { onRefresh() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button("检查登录页") { onOpenWebLogin() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else {
                    Button("重新检测") { onRefresh() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button("设置") { onOpenSettings() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Minimal Icon Footer

    private var footerToolbar: some View {
        HStack(spacing: 8) {
            Button { onOpenSettings() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("偏好设置")
            .help("偏好设置")

            Button { onRefresh() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("刷新")
            .help("刷新")

            Spacer()

            if provider == .geminiWeb {
                Button { onOpenWebLogin() } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开 Gemini 用量页")
                .help("打开 Gemini 用量页")
            } else if let url = provider.usagePortalURL {
                Button { NSWorkspace.shared.open(url) } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开官网")
                .help("打开官网")
            }
        }
    }
}

private struct InspectorRowHighlight: ViewModifier {
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(Color.primary.opacity(hovered ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 8))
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

private struct InspectorUsageChart: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let provider: ProviderKind
    let summary: ProviderUsageSummary
    @State private var hoveredBucketIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("24h")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                Spacer()

                if let idx = hoveredBucketIndex, summary.buckets.indices.contains(idx) {
                    let bucket = summary.buckets[idx]
                    Text("\(hourString(bucket.hourStart))  \(burnText(for: bucket))")
                        .glassForeground(provider.adaptiveRingColor(for: colorScheme))
                } else {
                    Text(totalText)
                        .glassForeground(.secondary)
                }
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel("过去 24 小时消耗")
            .accessibilityValue(totalText)

            HStack(alignment: .bottom, spacing: 4) {
                let scaleMax = max(summary.peakHourlyBurn, 8.0)
                ForEach(summary.buckets) { bucket in
                    let isHovered = hoveredBucketIndex == bucket.id
                    let activeSegments: Int = {
                        guard bucket.burnPercent > 0 else { return 0 }
                        return max(1, min(8, Int((bucket.burnPercent / scaleMax * 8.0).rounded(.up))))
                    }()

                    VStack(spacing: 2) {
                        Spacer(minLength: 0)
                        if activeSegments == 0 {
                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                .fill(Color.primary.opacity(isHovered ? 0.30 : (bucket.sampleCount > 0 ? 0.16 : 0.08)))
                                .frame(height: 2.5)
                        } else {
                            ForEach((0..<activeSegments).reversed(), id: \.self) { seg in
                                RoundedRectangle(cornerRadius: 1.2, style: .continuous)
                                    .fill(segmentColor(level: seg, total: activeSegments, isRecent: bucket.id >= 20, isHovered: isHovered))
                                    .frame(height: 3)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: 40)
                    .scaleEffect(y: isHovered && !reduceMotion ? 1.06 : 1.0, anchor: .bottom)
                    .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.80), value: isHovered)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(bucket.hourStart.formatted(.dateTime.month().day().hour().minute()))
                    .accessibilityValue(burnText(for: bucket))
                    .onHover { hovering in
                        hoveredBucketIndex = hovering ? bucket.id : (hoveredBucketIndex == bucket.id ? nil : hoveredBucketIndex)
                    }
                }
            }
            .frame(height: 42)
        }
        .padding(.top, 2)
    }

    private var totalText: String {
        guard summary.recentSampleCount > 0 else { return "暂无历史样本" }
        return formattedBurn(summary.totalBurn24h)
    }

    private func burnText(for bucket: HourlyBurnBucket) -> String {
        // An interval can contribute consumption to an hour between two samples.
        guard bucket.sampleCount > 0 || bucket.burnPercent > 0 else { return "暂无样本" }
        return formattedBurn(bucket.burnPercent)
    }

    private func segmentColor(level: Int, total: Int, isRecent: Bool, isHovered: Bool) -> Color {
        if isHovered {
            return provider.adaptiveRingColor(for: colorScheme)
        }
        let ratio = total > 1 ? Double(level) / Double(total - 1) : 1.0
        if isRecent {
            return Color(
                red: 0.14 + 0.14 * ratio,
                green: 0.66 + 0.22 * ratio,
                blue: 0.86 - 0.18 * ratio
            )
        }
        return Color(
            red: 0.56 - 0.24 * ratio,
            green: 0.38 + 0.32 * ratio,
            blue: 0.94
        )
    }

    private func hourString(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    private func formattedBurn(_ value: Double) -> String {
        if value <= 0 { return "0%" }
        if value < 0.05 { return "<0.1%" }
        if value >= 10 { return "−\(Int(value.rounded()))%" }
        return String(format: "−%.1f%%", value)
    }
}
