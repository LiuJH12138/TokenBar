import AppKit
import SwiftUI
import TokenBarCore

enum PopoverSortMode: String, CaseIterable {
    case all = "全部"
    case smart = "优先"
}

struct PopoverContentView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let coordinator: QuotaCoordinator
    let onOpenWebLogin: () -> Void
    let onOpenSettings: (SettingsTab) -> Void

    @State private var sortMode: PopoverSortMode = .all
    @State private var expandedProviders: Set<ProviderKind> = []
    @State private var dismissedResetEventID: UUID?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            VStack(spacing: 10) {
                headerBar

                if let recentReset = visibleRecentReset(now: now) {
                    resetToast(recentReset)
                }

                cardsSection(now: now)
                footerBar(now: now)
            }
            .padding(12)
            .frame(width: 344)
            .background {
                if reduceTransparency {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                }
            }
        }
        .task {
            await coordinator.popoverDidOpen()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("TokenBar")
                .font(.system(size: 13.5, weight: .semibold))
                .tracking(-0.2)

            if coordinator.isRefreshing {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.78)
            }

            Spacer(minLength: 4)

            Picker("排序", selection: $sortMode) {
                ForEach(PopoverSortMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 96)

            HStack(spacing: 2) {
                Button {
                    coordinator.settings.showFloatingHUD.toggle()
                } label: {
                    Image(systemName: coordinator.settings.showFloatingHUD ? "sidebar.left" : "rectangle.on.rectangle.slash")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundStyle(coordinator.settings.showFloatingHUD ? Color.accentColor : .secondary)
                .accessibilityLabel(coordinator.settings.showFloatingHUD ? "隐藏侧边悬浮胶囊" : "显示侧边悬浮胶囊")
                .help(coordinator.settings.showFloatingHUD ? "隐藏侧边悬浮胶囊" : "显示侧边悬浮胶囊")

                Button {
                    Task { await coordinator.refreshAll(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .keyboardShortcut("r", modifiers: .command)
                .accessibilityLabel("刷新")
                .help("刷新 (⌘R)")

                Button {
                    onOpenSettings(.general)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .keyboardShortcut(",", modifiers: .command)
                .accessibilityLabel("偏好设置")
                .help("偏好设置 (⌘,)")
            }
        }
        .padding(.horizontal, 2)
    }

    private func visibleRecentReset(now: Date) -> ResetEvent? {
        guard let latest = coordinator.recentResetEvents.first,
              latest.id != dismissedResetEventID,
              now.timeIntervalSince(latest.detectedAt) < 1800 else { return nil }
        return latest
    }

    private func resetToast(_ event: ResetEvent) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color(nsColor: .systemGreen))
                .frame(width: 6, height: 6)

            Text("\(event.provider.displayName) · \(event.windowLabel) 已重置")
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    dismissedResetEventID = event.id
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭重置提醒")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .systemGreen).opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var displayedSnapshots: [ProviderSnapshot] {
        let base = coordinator.orderedSnapshots
        guard sortMode == .smart else { return base }
        let order = coordinator.recommendation.rankedProviders
        return base.sorted { lhs, rhs in
            let li = order.firstIndex(of: lhs.provider) ?? Int.max
            let ri = order.firstIndex(of: rhs.provider) ?? Int.max
            return li < ri
        }
    }

    @ViewBuilder
    private func cardsSection(now: Date) -> some View {
        let snapshots = displayedSnapshots
        if snapshots.isEmpty {
            VStack(spacing: 8) {
                if coordinator.settings.enabledProviders.isEmpty {
                    Text("未启用订阅")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Button("打开设置") { onOpenSettings(.providers) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .appleGlassCard(cornerRadius: 13)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(snapshots) { snapshot in
                        ProviderCardView(
                            coordinator: coordinator,
                            snapshot: snapshot,
                            now: now,
                            isExpanded: expandedProviders.contains(snapshot.provider),
                            isRecommended: sortMode == .smart && coordinator.recommendation.recommendedProvider == snapshot.provider,
                            onToggleExpand: {
                                if expandedProviders.contains(snapshot.provider) {
                                    expandedProviders.remove(snapshot.provider)
                                } else {
                                    expandedProviders.insert(snapshot.provider)
                                }
                            },
                            onRefresh: {
                                Task { await coordinator.refresh(provider: snapshot.provider) }
                            },
                            onOpenWebLogin: onOpenWebLogin,
                            onOpenSettings: { onOpenSettings(.providers) }
                        )
                    }
                }
            }
            .frame(maxHeight: 490)
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: sortMode)
        }
    }

    private func footerBar(now: Date) -> some View {
        HStack(spacing: 8) {
            Text(TokenBarPalette.relativeSyncText(from: coordinator.lastUpdatedAt, now: now))
                .font(.system(size: 10.5))
                .glassForeground(.secondary)

            Spacer()

            Button("退出") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }
}
