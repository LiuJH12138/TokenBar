import SwiftUI
import TokenBarCore

struct QuotaProgressBar: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let window: QuotaWindow
    let provider: ProviderKind
    let now: Date

    var body: some View {
        let quota = QuotaPresentation(window)
        let tint = quota.tint(for: provider, scheme: scheme)
        let thickness: CGFloat = 5.5
        let animation: Animation? = reduceMotion ? nil : .smooth(duration: 0.40)
        let highContrast = contrast == .increased

        GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(highContrast ? 0.23 : 0.10))
                    .frame(height: thickness)
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.07), lineWidth: 0.5))

                if quota.fillFraction > 0 {
                    Capsule()
                        .fill(LinearGradient(colors: [tint, tint.mix(with: .white, by: highContrast ? 0 : 0.19)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: min(width, max(2, width * quota.fillFraction)), height: thickness)
                        .animation(animation, value: quota.fillFraction)
                }

                if let timeFraction = window.timeRemainingFraction(now: now) {
                    let markerWidth: CGFloat = highContrast ? 2.5 : 2
                    let x = max(0, min(width - markerWidth, width * timeFraction - markerWidth / 2))
                    Capsule().fill(Color.primary.opacity(highContrast ? 1 : 0.85))
                        .frame(width: markerWidth, height: thickness + 5)
                        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)).padding(-0.8))
                        .offset(x: x)
                        .animation(animation, value: timeFraction)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 12)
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
