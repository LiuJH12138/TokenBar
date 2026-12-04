import SwiftUI
import TokenBarCore

struct QuotaProgressBar: View {
    let window: QuotaWindow
    let provider: ProviderKind
    let now: Date

    private var fillFraction: Double {
        window.isLimitReached ? 0 : max(0, min(1, window.remainingPercent / 100.0))
    }

    private var timeFraction: Double? {
        window.timeRemainingFraction(now: now)
    }

    private var barColor: Color {
        TokenBarPalette.barColor(for: window, provider: provider)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.09))
                    .frame(height: 6)

                if fillFraction > 0 {
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [barColor.opacity(0.88), barColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(6, width * fillFraction), height: 6)
                        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: fillFraction)
                }

                if let timeFraction {
                    let xPos = max(2, min(width - 2, width * timeFraction))
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.78))
                        .frame(width: 2, height: 10)
                        .shadow(color: Color.black.opacity(0.28), radius: 1.5, y: 0.5)
                        .offset(x: xPos - 1)
                        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: timeFraction)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 12)
        .help(tooltipText)
    }

    private var tooltipText: String {
        var parts = ["剩余 \(Int(window.remainingPercent.rounded()))%（已用 \(Int(window.usedPercent.rounded()))%）"]
        if let clock = window.formattedResetClock() {
            parts.append("重置时间：\(clock)（\(window.formattedCountdown(now: now))）")
        } else {
            parts.append(window.formattedCountdown(now: now))
        }
        if let timeFraction {
            parts.append("周期剩余时间：\(Int((timeFraction * 100).rounded()))%")
        }
        return parts.joined(separator: "\n")
    }
}
