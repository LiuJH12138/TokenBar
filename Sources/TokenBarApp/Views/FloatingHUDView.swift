import AppKit
import SwiftUI
import TokenBarCore

@MainActor
@Observable
final class FloatingHUDState {
    var isHovered = false
    var hoveredProvider: ProviderKind?
    var selectedProvider: ProviderKind?
    var isDragging = false

    func isExpanded(alwaysShowPercent: Bool) -> Bool {
        isHovered || selectedProvider != nil || alwaysShowPercent
    }
}

struct FloatingHUDView: View {
    @Environment(\.colorScheme) private var colorScheme
    let coordinator: QuotaCoordinator
    let hudState: FloatingHUDState
    let onHoverCapsule: (Bool) -> Void
    let onSelectProvider: (ProviderKind, Int, Int) -> Void
    let onDragChanged: (CGPoint) -> Void
    let onDragEnded: (CGPoint) -> Void
    let onRefreshAll: () -> Void
    let onOpenSettings: () -> Void
    let onToggleEdge: () -> Void
    let onToggleAlwaysShowPercent: () -> Void
    let onHideHUD: () -> Void

    private var providers: [ProviderKind] {
        let enabled = ProviderKind.allCases.filter(coordinator.settings.enabledProviders.contains)
        return enabled.isEmpty ? [.chatgpt] : enabled
    }

    private var isExpanded: Bool {
        hudState.isExpanded(alwaysShowPercent: coordinator.settings.hudAlwaysShowPercent)
    }

    private var isRightDocked: Bool {
        coordinator.settings.hudDockEdge == .right
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let items = providers

            HStack(spacing: 0) {
                if isRightDocked { Spacer(minLength: 0) }

                VStack(spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.element) { index, kind in
                        hudRow(
                            kind: kind,
                            index: index,
                            total: items.count,
                            snapshot: coordinator.snapshots[kind],
                            hasRecentReset: hasRecentReset(for: kind, now: now),
                            now: now
                        )
                    }
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 6)
                .frame(width: isExpanded ? 104 : 52)
                .background {
                    AppleLiquidGlassBackground(cornerRadius: 26, isEmphasized: hudState.isHovered || hudState.isDragging)
                }
                .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .onHover { hovering in
                    onHoverCapsule(hovering)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .onChanged { _ in
                            onDragChanged(NSEvent.mouseLocation)
                        }
                        .onEnded { _ in
                            onDragEnded(NSEvent.mouseLocation)
                        }
                )
                .contextMenu {
                    Button("立即刷新") { onRefreshAll() }
                    Divider()
                    Button(coordinator.settings.hudAlwaysShowPercent ? "仅悬停显示数字" : "常驻显示数字") {
                        onToggleAlwaysShowPercent()
                    }
                    Button(isRightDocked ? "停靠左侧" : "停靠右侧") {
                        onToggleEdge()
                    }
                    Divider()
                    Button("偏好设置…") { onOpenSettings() }
                    Button("隐藏悬浮条") { onHideHUD() }
                    Button("退出 TokenBar") { NSApp.terminate(nil) }
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isExpanded)

                if !isRightDocked { Spacer(minLength: 0) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private func hudRow(
        kind: ProviderKind,
        index: Int,
        total: Int,
        snapshot: ProviderSnapshot?,
        hasRecentReset: Bool,
        now: Date
    ) -> some View {
        let isRowHovered = hudState.hoveredProvider == kind
        let isSelected = hudState.selectedProvider == kind

        Button {
            if !hudState.isDragging {
                onSelectProvider(kind, index, total)
            }
        } label: {
            HStack(spacing: isExpanded ? 6 : 0) {
                if isRightDocked && isExpanded {
                    percentLabel(for: kind, snapshot: snapshot)
                        .frame(width: 44, alignment: .trailing)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)))
                }

                QuotaRingView(
                    provider: kind,
                    snapshot: snapshot,
                    isSelected: isSelected,
                    isHovered: isRowHovered,
                    hasRecentReset: hasRecentReset,
                    diameter: 32
                )

                if !isRightDocked && isExpanded {
                    percentLabel(for: kind, snapshot: snapshot)
                        .frame(width: 44, alignment: .leading)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
                }
            }
            .padding(.vertical, 1)
            .padding(.horizontal, 1)
            .background {
                if isSelected || isRowHovered {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.primary.opacity(isSelected ? 0.11 : 0.06))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hudState.hoveredProvider = kind
            } else if hudState.hoveredProvider == kind {
                hudState.hoveredProvider = nil
            }
        }
        .help(tooltipText(for: kind, snapshot: snapshot, now: now))
    }

    private func percentLabel(for kind: ProviderKind, snapshot: ProviderSnapshot?) -> some View {
        let text: String
        let color: Color

        if let snapshot {
            switch snapshot.status {
            case .connected:
                if let pct = snapshot.headlineRemainingPercent {
                    text = "\(Int(pct.rounded()))%"
                    if pct < 15 {
                        color = Color(nsColor: .systemRed)
                    } else if pct < 35 {
                        color = Color(nsColor: .systemOrange)
                    } else {
                        color = kind.adaptiveRingColor(for: colorScheme)
                    }
                } else {
                    text = "OK"
                    color = kind.adaptiveRingColor(for: colorScheme)
                }
            case .needsAuth:
                text = "登录"
                color = Color(nsColor: .systemOrange)
            case .degraded:
                text = "受限"
                color = Color(nsColor: .systemOrange)
            case .error:
                text = "!"
                color = Color(nsColor: .systemRed)
            }
        } else {
            text = coordinator.isRefreshing ? "…" : "--"
            color = .secondary
        }

        return Text(text)
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private func hasRecentReset(for kind: ProviderKind, now: Date) -> Bool {
        coordinator.recentResetEvents.contains {
            $0.provider == kind && now.timeIntervalSince($0.detectedAt) < 1800
        }
    }

    private func tooltipText(for kind: ProviderKind, snapshot: ProviderSnapshot?, now: Date) -> String {
        guard let snapshot else { return kind.displayName }
        if snapshot.status == .connected, let primary = snapshot.primaryWindow {
            return "\(kind.displayName) · \(Int(primary.remainingPercent.rounded()))% · \(primary.formattedCompactCountdown(now: now))"
        }
        return "\(kind.displayName) · \(snapshot.statusMessage ?? "")"
    }
}
