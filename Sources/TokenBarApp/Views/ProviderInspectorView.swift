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
    let coordinator: QuotaCoordinator
    let provider: ProviderKind
    let onRefresh: () -> Void
    let onOpenSettings: () -> Void
    let onOpenWebLogin: () -> Void

    @State private var metricMode: InspectorMetricMode = .burnRate
    @State private var hoveredBucketIndex: Int?
    @State private var hoveredWindowId: String?

    private var snapshot: ProviderSnapshot? {
        coordinator.snapshots[provider]
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let summary = coordinator.usageSummary(for: provider, now: now)

            VStack(alignment: .leading, spacing: 14) {
                headerSection(now: now)

                if let snapshot {
                    switch snapshot.status {
                    case .connected:
                        if snapshot.windows.isEmpty {
                            Text(snapshot.statusMessage ?? "在限额范围内")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            windowsSection(snapshot: snapshot, now: now)
                        }
                    case .needsAuth, .degraded, .error:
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

                usageChartSection(summary: summary)

                if let models = snapshot?.modelStatuses, !models.isEmpty {
                    modelChipsSection(models: models)
                }

                footerToolbar
            }
            .padding(16)
            .frame(width: 368)
            .background {
                AppleLiquidGlassBackground(cornerRadius: 18, isEmphasized: true)
            }
        }
        .padding(2)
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
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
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
                        .help(mode.helpText)
                    }
                }
                .padding(2)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            }

            HStack(spacing: 8) {
                Text(compactPlanText)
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
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var compactPlanText: String {
        if let plan = snapshot?.planTitle, !plan.isEmpty {
            return plan
                .replacingOccurrences(of: "ChatGPT ", with: "")
                .replacingOccurrences(of: "反重力 · ", with: "")
        }
        return provider.shortSubtitle
    }

    // MARK: - Windows Grid

    private func windowsSection(snapshot: ProviderSnapshot, now: Date) -> some View {
        VStack(spacing: 4) {
            ForEach(snapshot.windows) { window in
                let metrics = coordinator.burnMetrics(for: provider, window: window, now: now)
                windowRow(window: window, metrics: metrics, now: now)
            }
        }
    }

    private func windowRow(window: QuotaWindow, metrics: WindowBurnMetrics, now: Date) -> some View {
        let barTint = adaptiveWindowColor(for: window)
        let remainingInt = Int(window.remainingPercent.rounded())
        let isHovered = hoveredWindowId == window.id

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

            compactPaceBar(window: window, tint: barTint, now: now)
                .frame(width: 60, height: 10)

            Group {
                if metricMode == .burnRate, let rateText = metrics.formattedBurnRate {
                    Text(rateText)
                        .foregroundStyle(rateColor(metrics: metrics, window: window, now: now))
                } else {
                    Text("\(remainingInt)%")
                        .foregroundStyle(barTint)
                }
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .frame(width: 52, alignment: .trailing)

            Text(rightColumnText(window: window, metrics: metrics, now: now))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(rightColumnColor(window: window, metrics: metrics, now: now))
                .lineLimit(1)
                .frame(width: 68, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.055 : 0))
        )
        .padding(.horizontal, -6)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                hoveredWindowId = hovering ? window.id : (hoveredWindowId == window.id ? nil : hoveredWindowId)
            }
        }
        .help(rowTooltip(window: window, metrics: metrics, now: now))
    }

    private func compactPaceBar(window: QuotaWindow, tint: Color, now: Date) -> some View {
        let fillFraction = window.isLimitReached ? 0 : max(0, min(1, window.remainingPercent / 100.0))
        let timeFraction = window.timeRemainingFraction(now: now)

        return GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 3.5)

                if fillFraction > 0 {
                    Capsule(style: .continuous)
                        .fill(tint)
                        .frame(width: max(3.5, w * fillFraction), height: 3.5)
                        .animation(.spring(response: 0.40, dampingFraction: 0.85), value: fillFraction)
                }

                if let timeFraction {
                    let x = max(1, min(w - 1, w * timeFraction))
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.75))
                        .frame(width: 1.5, height: 7.5)
                        .offset(x: x - 0.75)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
    }

    private func rightColumnText(window: QuotaWindow, metrics: WindowBurnMetrics, now: Date) -> String {
        if window.isLimitReached {
            return window.formattedCompactResetClock() ?? "已用尽"
        }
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
        if let clock = window.formattedCompactResetClock() {
            return clock
        }
        return window.remainingPercent >= 99.5 ? "满额" : "—"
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
        if window.isLimitReached || window.remainingPercent < 15 {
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
        var lines = ["\(window.label) · 剩余 \(Int(window.remainingPercent.rounded()))%"]
        if let rate = metrics.formattedBurnRate {
            lines.append("速率：\(rate)\(metrics.isWindowAverage ? "（周期均值）" : "")")
        }
        if let proj = metrics.formattedProjection(window: window, now: now) {
            lines.append("预估：\(proj)")
        }
        if let clock = window.formattedResetClock() {
            lines.append("重置：\(clock)（\(window.formattedCompactCountdown(now: now))）")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 24h Segmented Equalizer Chart

    private func usageChartSection(summary: ProviderUsageSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("24h")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                Spacer()

                if let idx = hoveredBucketIndex, summary.buckets.indices.contains(idx) {
                    let bucket = summary.buckets[idx]
                    Text("\(hourString(bucket.hourStart))  -\(formattedBurn(bucket.burnPercent))")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(provider.adaptiveRingColor(for: colorScheme))
                } else {
                    Text(summary.totalBurn24h > 0.05 ? "-\(formattedBurn(summary.totalBurn24h))" : "0%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .bottom, spacing: 4) {
                let scaleMax = max(summary.peakHourlyBurn, 8.0)
                ForEach(summary.buckets) { bucket in
                    let isHovered = hoveredBucketIndex == bucket.id
                    let activeSegments: Int = {
                        guard bucket.burnPercent > 0.05 else { return 0 }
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
                    .scaleEffect(y: isHovered ? 1.06 : 1.0, anchor: .bottom)
                    .animation(.spring(response: 0.22, dampingFraction: 0.80), value: isHovered)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        hoveredBucketIndex = hovering ? bucket.id : (hoveredBucketIndex == bucket.id ? nil : hoveredBucketIndex)
                    }
                }
            }
            .frame(height: 42)
        }
        .padding(.top, 2)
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
        if value < 0.05 { return "0%" }
        if value >= 10 { return "\(Int(value.rounded()))%" }
        return String(format: "%.1f%%", value)
    }

    // MARK: - Models & Error States

    private func modelChipsSection(models: [ModelAvailability]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(models.prefix(8)) { item in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(item.available ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                            .frame(width: 4, height: 4)
                        Text(item.modelName)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                }
            }
        }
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
            .help("偏好设置")

            Button { onRefresh() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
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
                .help("打开官网")
            }
        }
    }

    private func adaptiveWindowColor(for window: QuotaWindow) -> Color {
        if window.isLimitReached || window.remainingPercent < 15 {
            return Color(nsColor: .systemRed)
        }
        if window.remainingPercent < 35 {
            return Color(nsColor: .systemOrange)
        }
        if provider == .antigravity && window.id.lowercased().hasPrefix("3p") {
            return Color(nsColor: .systemTeal)
        }
        return provider.adaptiveRingColor(for: colorScheme)
    }
}
