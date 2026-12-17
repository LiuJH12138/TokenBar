import AppKit
import SwiftUI
import TokenBarCore

struct MenuBarLabelView: View {
    let coordinator: QuotaCoordinator

    private typealias Entry = (provider: ProviderKind, quota: QuotaPresentation)

    private var entries: [Entry] {
        ProviderKind.allCases.filter(coordinator.settings.enabledProviders.contains).map { kind in
            (kind, QuotaPresentation(snapshot: coordinator.snapshots[kind]))
        }
    }

    private var hasRecentReset: Bool {
        coordinator.recentResetEvents.contains {
            coordinator.settings.enabledProviders.contains($0.provider) && Date.now.timeIntervalSince($0.detectedAt) < 1800
        }
    }

    var body: some View {
        let all = entries
        let bars = all.prefix(3)
        let summary = all.isEmpty ? "未启用订阅" : all.map {
            "\($0.provider.displayName) \($0.quota.summary)"
        }.joined(separator: "，")
        HStack(spacing: 5) {
            if all.isEmpty {
                Image(systemName: "gearshape.circle")
            } else {
                switch coordinator.settings.menuBarStyle {
                case .barsOnly, .barsAndPercent:
                    Image(nsImage: renderBarsImage(bars))
                    if coordinator.settings.menuBarStyle == .barsAndPercent {
                        Text(compactPercentText(bars))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                    }
                case .iconOnly:
                    Image(systemName: iconSymbolName(for: all))
                        .symbolRenderingMode(.hierarchical)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        // MenuBarExtra forwards the label to AXTitle but drops a separate AXValue.
        .accessibilityLabel("TokenBar 额度，\(summary)")
        .accessibilityHint("打开额度与设置")
    }

    private func iconSymbolName(for entries: [Entry]) -> String {
        if hasRecentReset { return "sparkles" }
        if entries.contains(where: { entry in
            guard let pct = entry.quota.remaining else { return false }
            return pct <= coordinator.settings.lowQuotaThresholdPercent
        }) { return "gauge.with.dots.needle.0percent" }
        return "gauge.with.dots.needle.67percent"
    }

    private func compactPercentText(_ entries: ArraySlice<Entry>) -> String {
        if entries.count == 1, let entry = entries.first { return entry.quota.percentText }
        return entries.map { $0.quota.number ?? "–" }.joined(separator: "·")
    }

    private func renderBarsImage(_ entries: ArraySlice<Entry>) -> NSImage {
        let width: CGFloat = 20
        let height: CGFloat = 13
        let showDot = hasRecentReset

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let count = entries.count
            let barH: CGFloat = count >= 3 ? 2.5 : 3.2
            let gap: CGFloat = count >= 3 ? 1.8 : 2.6
            let barW: CGFloat = showDot ? 15.5 : 19.0
            let totalH = barH * CGFloat(count) + gap * CGFloat(max(0, count - 1))
            let baseY = (rect.height - totalH) * 0.5

            // Draw top-to-bottom in flipped=false coordinates (highest y = first entry).
            for (index, entry) in entries.enumerated() {
                let y = baseY + CGFloat(count - 1 - index) * (barH + gap)
                let track = NSRect(x: 0.5, y: y, width: barW, height: barH)
                let radius = barH / 2
                NSColor.labelColor.withAlphaComponent(0.22).setFill()
                NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

                guard entry.quota.fillFraction > 0 else { continue }
                var fill = track
                fill.size.width = max(barH, barW * entry.quota.fillFraction)
                entry.quota.menuBarColor(for: entry.provider).setFill()
                NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()
            }

            if showDot {
                let dotRect = NSRect(x: rect.width - 3.6, y: rect.height - 4.2, width: 3.4, height: 3.4)
                NSColor.systemGreen.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
