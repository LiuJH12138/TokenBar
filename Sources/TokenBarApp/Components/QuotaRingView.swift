import SwiftUI
import TokenBarCore

struct QuotaRingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let provider: ProviderKind
    let quota: QuotaPresentation
    let isSelected: Bool
    let isHovered: Bool
    let hasRecentReset: Bool
    var diameter: CGFloat = 34

    private var strokeWidth: CGFloat {
        isSelected || isHovered ? 2.7 : 2.3
    }

    var body: some View {
        let ringColor = quota.tint(for: provider, scheme: colorScheme)
        let remainingFraction = quota.fillFraction
        ZStack {
            // Subtle selection halo
            if isSelected {
                Circle()
                    .fill(ringColor.opacity(colorScheme == .dark ? 0.16 : 0.12))
                    .frame(width: diameter + 6, height: diameter + 6)
            } else if hasRecentReset {
                Circle()
                    .stroke(Color(nsColor: .systemGreen).opacity(0.42), lineWidth: 1.1)
                    .frame(width: diameter + 5, height: diameter + 5)
            }

            // Translucent glass inner medallion (lets wallpaper softly shine through)
            Circle()
                .fill(Color.primary.opacity(isHovered || isSelected ? 0.08 : 0.04))
                .overlay {
                    Circle()
                        .stroke(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.35), lineWidth: 0.5)
                }
                .frame(width: diameter - 4.5, height: diameter - 4.5)

            // Circular track
            if quota.status == .needsAuth || quota.status == .error {
                Circle()
                    .stroke(
                        ringColor.opacity(0.45),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, dash: [2.8, 3.4])
                    )
                    .frame(width: diameter, height: diameter)
            } else {
                Circle()
                    .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: strokeWidth)
                    .frame(width: diameter, height: diameter)
            }

            // Remaining quota arc (clean crisp stroke, gentle colored bloom, no dark shadow)
            if remainingFraction > 0 {
                Circle()
                    .trim(from: 0, to: remainingFraction)
                    .stroke(
                        ringColor,
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: diameter, height: diameter)
                    .shadow(color: ringColor.opacity(isHovered || isSelected ? 0.42 : 0.22), radius: isHovered || isSelected ? 3.5 : 1.5)
                    .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.84), value: remainingFraction)
            }

            // Brand mark
            ProviderBrandIcon(provider: provider, size: diameter * 0.48)
                .opacity(quota.status == .needsAuth ? 0.55 : 1.0)
        }
        .frame(width: diameter + 6, height: diameter + 6)
        .scaleEffect(isHovered && !reduceMotion ? 1.06 : 1.0)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.78), value: isHovered)
    }
}
