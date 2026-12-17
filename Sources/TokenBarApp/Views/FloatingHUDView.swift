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

/// Shared with AppKit so a row's center stays aligned when providers change.
enum HUDLayout {
    static let rowHeight: CGFloat = 40
    static let spacing: CGFloat = 8
    static let innerPadding: CGFloat = 9
    static let outerPadding: CGFloat = 6
    static let horizontalInset: CGFloat = 8
    static let collapsedWidth: CGFloat = 52
    static let expandedWidth: CGFloat = 104
    static let panelWidth = expandedWidth + horizontalInset * 2

    static func height(rows: Int) -> CGFloat {
        let count = max(1, rows)
        return CGFloat(count) * rowHeight + CGFloat(count - 1) * spacing + 2 * (innerPadding + outerPadding)
    }

    static func rowCenter(fromTop index: Int) -> CGFloat {
        innerPadding + outerPadding + rowHeight / 2 + CGFloat(index) * (rowHeight + spacing)
    }
}

struct FloatingHUDView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragActive = false

    let coordinator: QuotaCoordinator
    let hudState: FloatingHUDState
    let onHoverCapsule: (Bool) -> Void
    let onSelectProvider: (ProviderKind) -> Void
    let onDragChanged: (CGPoint) -> Void
    let onDragEnded: (CGPoint?) -> Void
    let onRefreshAll: () -> Void
    let onOpenSettings: (SettingsTab) -> Void
    let onToggleEdge: () -> Void
    let onToggleAlwaysShowPercent: () -> Void
    let onHideHUD: () -> Void

    private var isExpanded: Bool {
        !coordinator.settings.enabledProviders.isEmpty &&
            hudState.isExpanded(alwaysShowPercent: coordinator.settings.hudAlwaysShowPercent)
    }

    private var isRightDocked: Bool {
        coordinator.settings.hudDockEdge == .right
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let items = ProviderKind.allCases.filter(coordinator.settings.enabledProviders.contains)
            HStack(spacing: 0) {
                if isRightDocked { Spacer(minLength: 0) }

                VStack(spacing: HUDLayout.spacing) {
                    if items.isEmpty {
                        settingsRing
                    }
                    ForEach(items) { kind in
                        hudRow(kind: kind, snapshot: coordinator.snapshots[kind], now: context.date)
                    }
                }
                .padding(.vertical, HUDLayout.innerPadding)
                .padding(.horizontal, 6)
                .frame(width: isExpanded ? HUDLayout.expandedWidth : HUDLayout.collapsedWidth)
                .background {
                    AppleLiquidGlassBackground(cornerRadius: 26, isEmphasized: hudState.isHovered || hudState.isDragging)
                }
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(.primary.opacity(contrast == .increased ? 0.66 : 0.26))
                        .frame(width: 16, height: 2.5)
                        .padding(.top, 4)
                        .opacity(hudState.isHovered || hudState.isDragging ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hudState.isHovered)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .onHover(perform: onHoverCapsule)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .updating($dragActive) { _, active, _ in active = true }
                        .onChanged { _ in onDragChanged(NSEvent.mouseLocation) }
                        .onEnded { _ in onDragEnded(NSEvent.mouseLocation) }
                )
                .onChange(of: dragActive) { _, active in
                    // GestureState also resets when the system cancels without calling onEnded.
                    if !active { onDragEnded(nil) }
                }
                .contextMenu {
                    Button("立即刷新", action: onRefreshAll).disabled(items.isEmpty)
                    Divider()
                    Button(coordinator.settings.hudAlwaysShowPercent ? "仅悬停显示数字" : "常驻显示数字",
                           action: onToggleAlwaysShowPercent)
                        .disabled(items.isEmpty)
                    Button(isRightDocked ? "停靠左侧" : "停靠右侧", action: onToggleEdge)
                    Divider()
                    Button("偏好设置…") { onOpenSettings(.general) }
                    Button(coordinator.settings.showMenuBarExtra ? "隐藏悬浮条" : "隐藏悬浮条并显示菜单栏", action: onHideHUD)
                    Button("退出 TokenBar") { NSApp.terminate(nil) }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82), value: isExpanded)

                if !isRightDocked { Spacer(minLength: 0) }
            }
            .padding(.horizontal, HUDLayout.horizontalInset)
            .padding(.vertical, HUDLayout.outerPadding)
        }
    }

    private var settingsRing: some View {
        Button {
            if !hudState.isDragging && !dragActive { onOpenSettings(.providers) }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 2.3))
                .frame(width: HUDLayout.rowHeight, height: HUDLayout.rowHeight)
                .contentShape(Circle())
        }
        .buttonStyle(.glassIcon)
        .accessibilityLabel("订阅源设置")
        .accessibilityValue("未启用订阅")
        .help("未启用订阅，点击打开订阅源设置")
    }

    private func hudRow(kind: ProviderKind, snapshot: ProviderSnapshot?, now: Date) -> some View {
        let isRowHovered = hudState.hoveredProvider == kind
        let isSelected = hudState.selectedProvider == kind
        let quota = QuotaPresentation(snapshot: snapshot)
        let recentReset = coordinator.recentResetEvents.contains {
            $0.provider == kind && now.timeIntervalSince($0.detectedAt) < 1800
        }
        let summary = summaryText(for: quota, snapshot: snapshot, now: now)

        return Button {
            if !hudState.isDragging && !dragActive { onSelectProvider(kind) }
        } label: {
            HStack(spacing: isExpanded ? 7 : 0) {
                if isRightDocked && isExpanded {
                    percentLabel(for: kind, quota: quota)
                        .frame(width: 45, alignment: .trailing)
                        .transition(.opacity)
                }

                QuotaRingView(
                    provider: kind,
                    quota: quota,
                    isSelected: isSelected,
                    isHovered: isRowHovered,
                    hasRecentReset: recentReset,
                    dockEdge: coordinator.settings.hudDockEdge
                )
                .frame(width: HUDLayout.rowHeight, height: HUDLayout.rowHeight)

                if !isRightDocked && isExpanded {
                    percentLabel(for: kind, quota: quota)
                        .frame(width: 45, alignment: .leading)
                        .transition(.opacity)
                }
            }
            .background {
                if isSelected {
                    let tint = quota.tint(for: kind, scheme: colorScheme)
                    Capsule()
                        .fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.10))
                        .overlay {
                            Capsule().strokeBorder(
                                LinearGradient(colors: [.primary.opacity(0.14), .white.opacity(0.35)],
                                               startPoint: .top, endPoint: .bottom),
                                lineWidth: 0.75
                            )
                        }
                        .padding(.horizontal, -2)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.glassPillRow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.displayName)
        .accessibilityValue(recentReset ? "\(summary)，最近已重置" : summary)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isSelected ? "关闭额度详情" : "打开额度详情")
        .onHover { hovering in
            if hovering {
                hudState.hoveredProvider = kind
            } else if hudState.hoveredProvider == kind {
                hudState.hoveredProvider = nil
            }
        }
        .help("\(kind.displayName) · \(summary)")
    }

    private func percentLabel(for kind: ProviderKind, quota: QuotaPresentation) -> some View {
        let text = switch quota.status {
        case .connected: quota.percentText
        case .needsAuth: "登录"
        case .degraded: "受限"
        case .error: "!"
        case nil: coordinator.isRefreshing ? "…" : "—"
        }
        return Text(text)
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: text)
            .glassForeground(quota.tint(for: kind, scheme: colorScheme))
            .lineLimit(1)
            .minimumScaleFactor(0.9)
    }

    private func summaryText(for quota: QuotaPresentation, snapshot: ProviderSnapshot?, now: Date) -> String {
        if let window = quota.window {
            return "\(quota.summary)，\(window.formattedCountdown(now: now))"
        }
        if let message = snapshot?.statusMessage, !message.isEmpty { return message }
        return snapshot == nil && coordinator.isRefreshing ? "同步中" : quota.summary
    }
}
