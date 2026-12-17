import SwiftUI
import TokenBarCore

/// Tracks hover over the entire plot, including the gaps between columns. Only this
/// view updates as the pointer moves. The fixed header keeps the plot stationary.
struct InspectorUsageChart: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let provider: ProviderKind
    let summary: ProviderUsageSummary
    let now: Date
    @State private var hoveredIndex: Int?

    private var tint: Color { provider.adaptiveRingColor(for: scheme) }
    private var total: String { "总计 \(percent(summary.totalBurn24h))" }
    private var peak: String { "峰值 \(percent(summary.peakHourlyBurn))" }

    var body: some View {
        VStack(spacing: 7) {
            header
            GeometryReader { proxy in
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        ForEach(0..<4) { line in
                            if line > 0 { Spacer() }
                            Rectangle()
                                .fill(.primary.opacity(contrast == .increased ? 0.35 : 0.11))
                                .frame(height: 0.5)
                        }
                    }
                    .accessibilityHidden(true)
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(summary.buckets) { bucket in
                            column(bucket, height: proxy.size.height)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard case let .active(point) = phase, proxy.size.width > 0,
                          !summary.buckets.isEmpty else {
                        hoveredIndex = nil
                        return
                    }
                    let count = summary.buckets.count
                    let index = min(count - 1, max(0, Int(point.x / proxy.size.width * CGFloat(count))))
                    if index != hoveredIndex { hoveredIndex = index }
                }
            }
            .frame(height: 60)

            HStack(spacing: 0) {
                ForEach(summary.buckets) { bucket in
                    if bucket.id.isMultiple(of: 6) {
                        Text(clock(bucket.hourStart))
                        Spacer(minLength: 0)
                    }
                }
                Text("现在")
            }
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .glassForeground(.secondary)
            .accessibilityHidden(true)
        }
    }

    private var header: some View {
        ZStack {
            HStack(spacing: 6) {
                Text("24 小时消耗")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                if summary.recentSampleCount > 0 {
                    GlassBadge(text: total, tint: tint)
                    GlassBadge(text: peak)
                } else {
                    GlassBadge(text: "暂无历史样本")
                }
            }
            .opacity(hoveredIndex == nil ? 1 : 0)

            if let hoveredIndex, summary.buckets.indices.contains(hoveredIndex) {
                let bucket = summary.buckets[hoveredIndex]
                HStack(spacing: 8) {
                    Text(interval(bucket)).frame(width: 90, alignment: .trailing)
                    Text(burnText(bucket))
                        .glassForeground(tint)
                        .frame(width: 84, alignment: .leading)
                }
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.88)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background {
                    if reduceTransparency {
                        Capsule().fill(Color(nsColor: .controlBackgroundColor))
                    } else {
                        Capsule().fill(.regularMaterial)
                    }
                    Capsule().strokeBorder(.primary.opacity(0.15), lineWidth: 0.5)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(height: 27)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("过去 24 小时消耗")
        .accessibilityValue(summary.recentSampleCount > 0 ? "\(total)，每小时\(peak)" : "暂无历史样本")
    }

    private func column(_ bucket: HourlyBurnBucket, height: CGFloat) -> some View {
        let selected = hoveredIndex == bucket.id
        let muted = hoveredIndex != nil && !selected
        let amount = bucket.burnPercent / max(summary.peakHourlyBurn, 1)
        let bar = UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
        return ZStack(alignment: .bottom) {
            if selected {
                RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.14))
            }
            if amount > 0 {
                bar.fill(LinearGradient(
                    colors: [tint.mix(with: .white, by: selected ? 0.26 : 0.12), tint.opacity(selected ? 1 : 0.68)],
                    startPoint: .top, endPoint: .bottom
                ))
                .frame(height: max(2, height * amount))
                .padding(.horizontal, 2)
            } else {
                Capsule().fill(.primary.opacity(bucket.sampleCount > 0 ? 0.25 : 0.10))
                    .frame(height: 2)
                    .padding(.horizontal, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .opacity(muted && contrast != .increased ? 0.55 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("\(bucket.hourStart.formatted(.dateTime.month().day())) \(interval(bucket))")
        .accessibilityValue(burnText(bucket))
    }

    private func interval(_ bucket: HourlyBurnBucket) -> String {
        let end = min(now, bucket.hourStart.addingTimeInterval(3600))
        return "\(clock(bucket.hourStart)) – \(clock(end))"
    }

    private func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    private func burnText(_ bucket: HourlyBurnBucket) -> String {
        // An interval spanning two samples can contribute usage to an otherwise empty hour.
        guard bucket.sampleCount > 0 || bucket.burnPercent > 0 else { return "暂无样本" }
        return "消耗 \(percent(bucket.burnPercent))"
    }

    private func percent(_ value: Double) -> String {
        if value > 0 && value < 0.05 { return "<0.1%" }
        return value.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }
}
