import SwiftUI
import TokenBarCore

struct QuotaProgressBar: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let window: QuotaWindow
    let provider: ProviderKind
    let now: Date
    var compact = false

    var body: some View {
        let quota = QuotaPresentation(window)
        let tint = quota.tint(for: provider, scheme: scheme)
        let thickness: CGFloat = compact ? 3.5 : 6
        let animation: Animation? = reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86)

        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                    .frame(height: thickness)

                if quota.fillFraction > 0 {
                    Capsule()
                        .fill(LinearGradient(colors: [tint.opacity(0.88), tint], startPoint: .leading, endPoint: .trailing))
                        .frame(width: min(width, max(thickness, width * quota.fillFraction)), height: thickness)
                        .animation(animation, value: quota.fillFraction)
                }

                if let timeFraction = window.timeRemainingFraction(now: now) {
                    let markerWidth: CGFloat = compact ? 1.5 : 2
                    let x = max(markerWidth, min(width - markerWidth, width * timeFraction))
                    Capsule().fill(Color.primary.opacity(0.78))
                        .frame(width: markerWidth, height: thickness + 4)
                        .shadow(color: Color.black.opacity(0.28), radius: compact ? 0 : 1.5, y: 0.5)
                        .offset(x: x - markerWidth / 2)
                        .animation(animation, value: timeFraction)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: compact ? 10 : 12)
        .help(tooltipText)
        .accessibilityHidden(true)
    }

    private var tooltipText: String {
        let quota = QuotaPresentation(window)
        var parts = [quota.summary]
        if window.hasValidUsage && !quota.isDepleted {
            parts[0] += "（已用 \(Int(window.usedPercent.rounded()))%）"
        }
        if let clock = window.formattedResetClock(now: now) {
            parts.append("重置时间 \(clock)（\(window.formattedCountdown(now: now))）")
        } else {
            parts.append(window.formattedCountdown(now: now))
        }
        if let timeFraction = window.timeRemainingFraction(now: now) {
            parts.append("周期剩余时间 \(Int((timeFraction * 100).rounded()))%")
        }
        return parts.joined(separator: "\n")
    }
}
