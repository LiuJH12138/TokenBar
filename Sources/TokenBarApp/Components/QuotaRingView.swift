import SwiftUI
import TokenBarCore

struct QuotaRingView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let provider: ProviderKind
    let quota: QuotaPresentation
    var isSelected = false
    var isHovered = false
    var hasRecentReset = false
    var diameter: CGFloat = 34
    var dockEdge: HUDDockEdge?

    var body: some View {
        let tint = quota.tint(for: provider, scheme: scheme)
        let active = isSelected || isHovered
        let highContrast = contrast == .increased
        let stroke = diameter * (active || highContrast ? 0.086 : 0.075)
        let track = Circle().inset(by: stroke / 2)
        let unavailable = quota.status == .needsAuth || quota.status == .error || quota.status == .degraded
        let motion: Animation? = reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.77)

        ZStack {
            if hasRecentReset {
                Circle().inset(by: -2).stroke(.green.opacity(0.65), lineWidth: 1)
            }
            Circle()
                .inset(by: stroke + 1.5)
                .fill(LinearGradient(
                    colors: [.white.opacity(scheme == .dark ? 0.12 : 0.64), tint.opacity(active ? 0.15 : 0.045)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .overlay(Circle().inset(by: stroke + 1.5).stroke(.primary.opacity(0.09), lineWidth: 0.5))

            if unavailable {
                track.stroke(tint.opacity(highContrast ? 1 : 0.67),
                             style: StrokeStyle(lineWidth: stroke, lineCap: .round, dash: [2.4, 3.6]))
            } else {
                track.stroke(
                    LinearGradient(colors: [.primary.opacity(highContrast ? 0.42 : 0.18), .primary.opacity(0.08)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: stroke
                )
                .shadow(color: .white.opacity(scheme == .dark ? 0.14 : 0.70), radius: 0.4, y: 0.7)
            }

            if quota.fillFraction > 0 {
                track.trim(from: 0, to: quota.fillFraction)
                    .stroke(
                        LinearGradient(colors: [tint, tint.mix(with: .white, by: highContrast ? 0 : 0.19), tint],
                                       startPoint: .leading, endPoint: .bottomTrailing),
                        style: StrokeStyle(lineWidth: stroke, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: tint.opacity(active ? 0.42 : 0.13), radius: active ? 3 : 1)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.44), value: quota.fillFraction)
            }

            ProviderBrandIcon(provider: provider, size: diameter * 0.48)
                .opacity(unavailable && !highContrast ? 0.68 : 1)
        }
        .frame(width: diameter, height: diameter)
        .scaleEffect(reduceMotion ? 1 : (isHovered ? 1.055 : (isSelected ? 1.025 : 1)))
        .overlay(alignment: dockEdge == .right ? .trailing : .leading) {
            if isSelected, let dockEdge {
                Capsule()
                    .fill(highContrast ? Color.primary : tint)
                    .frame(width: 2.5, height: 15)
                    .offset(x: dockEdge == .right ? 6.5 : -6.5)
                    .transition(.opacity)
            }
        }
        .animation(motion, value: isHovered)
        .animation(motion, value: isSelected)
        .accessibilityHidden(true)
    }
}
