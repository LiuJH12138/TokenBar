import AppKit
import SwiftUI
import TokenBarCore

struct MenuBarLabelView: View {
    let coordinator: QuotaCoordinator

    private var barEntries: [(provider: ProviderKind, percent: Double?)] {
        let enabledOrder = ProviderKind.allCases.filter(coordinator.settings.enabledProviders.contains)
        let active = enabledOrder.prefix(3).map { kind in
            (provider: kind, percent: coordinator.snapshots[kind]?.headlineRemainingPercent)
        }
        if active.isEmpty {
            return [(.chatgpt, nil), (.antigravity, nil)]
        }
        if active.count == 1 {
            return Array(active)
        }
        return Array(active)
    }

    private var hasRecentReset: Bool {
        guard let latest = coordinator.recentResetEvents.first else { return false }
        return Date.now.timeIntervalSince(latest.detectedAt) < 1800
    }

    private var hasLowQuota: Bool {
        coordinator.orderedSnapshots.contains { snapshot in
            guard let pct = snapshot.headlineRemainingPercent else { return false }
            return pct <= coordinator.settings.lowQuotaThresholdPercent
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            switch coordinator.settings.menuBarStyle {
            case .barsOnly:
                Image(nsImage: renderBarsImage())
                    .accessibilityLabel("TokenBar 额度")
            case .barsAndPercent:
                Image(nsImage: renderBarsImage())
                Text(compactPercentText)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
            case .iconOnly:
                Image(systemName: iconSymbolName)
                    .symbolRenderingMode(.hierarchical)
            }
        }
    }

    private var iconSymbolName: String {
        if hasRecentReset { return "sparkles" }
        if hasLowQuota { return "gauge.with.dots.needle.0percent" }
        return "gauge.with.dots.needle.67percent"
    }

    private var compactPercentText: String {
        let values = barEntries.compactMap { entry -> String? in
            entry.percent.map { "\(Int($0.rounded()))" }
        }
        if values.isEmpty {
            return coordinator.isRefreshing ? "…" : "--"
        }
        if values.count == 1 {
            return "\(values[0])%"
        }
        return values.joined(separator: "·")
    }

    private func renderBarsImage() -> NSImage {
        let entries = barEntries
        let width: CGFloat = 20
        let height: CGFloat = 13
        let showDot = hasRecentReset

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let count = entries.count
            let barH: CGFloat = count >= 3 ? 2.5 : 3.2
            let gap: CGFloat = count >= 3 ? 1.8 : 2.6
            let barW: CGFloat = showDot ? 15.5 : 19.0
            let startX: CGFloat = 0.5
            let totalH = barH * CGFloat(count) + gap * CGFloat(max(0, count - 1))
            let baseY = (rect.height - totalH) * 0.5

            // Draw top-to-bottom in flipped=false coordinates (highest y = first entry)
            for (index, entry) in entries.enumerated() {
                let reverseIndex = count - 1 - index
                let y = baseY + CGFloat(reverseIndex) * (barH + gap)
                drawMiniBar(
                    rect: NSRect(x: startX, y: y, width: barW, height: barH),
                    percent: entry.percent,
                    provider: entry.provider
                )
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

    private func drawMiniBar(rect: NSRect, percent: Double?, provider: ProviderKind) {
        let radius = rect.height * 0.5
        let trackPath = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(0.22).setFill()
        trackPath.fill()

        guard let percent else { return }
        let clamped = max(0, min(100, percent)) / 100.0
        guard clamped > 0 else { return }
        let fillW = max(rect.height, rect.width * clamped)
        let fillRect = NSRect(x: rect.minX, y: rect.minY, width: fillW, height: rect.height)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
        TokenBarPalette.barNSColor(for: percent, provider: provider).setFill()
        fillPath.fill()
    }
}
