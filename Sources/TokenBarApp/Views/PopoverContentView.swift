import AppKit
import SwiftUI
import TokenBarCore

enum PopoverSortMode: String, CaseIterable {
    case all = "全部"
    case smart = "优先"
}

struct PopoverContentView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let coordinator: QuotaCoordinator
    let onOpenWebLogin: () -> Void
    let onOpenSettings: (SettingsTab) -> Void

    @State private var sortMode: PopoverSortMode = .all
    @State private var expandedProviders: Set<ProviderKind> = []
    @State private var dismissedResetEventID: UUID?

    private var transition: Animation? {
        reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.88)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let recommendation = coordinator.recommendation
            ScrollViewReader { proxy in
                VStack(spacing: 10) {
                    headerBar

                    if let recentReset = visibleRecentReset(now: now) {
                        resetToast(recentReset)
                    }
                    if let kind = recommendation.recommendedProvider {
                        recommendationBanner(kind, reason: recommendation.reason) {
                            if !expandedProviders.insert(kind).inserted {
                                withAnimation(transition) { proxy.scrollTo(kind, anchor: .top) }
                            }
                        }
                    }

                    cardsSection(now: now, recommendation: recommendation)
                        .onChange(of: sortMode) { _, _ in
                            if let first = displayedSnapshots(recommendation.rankedProviders).first {
                                withAnimation(transition) { proxy.scrollTo(first.provider, anchor: .top) }
                            }
                        }
                        .onChange(of: expandedProviders) { old, new in
                            if let kind = new.subtracting(old).first {
                                withAnimation(transition) { proxy.scrollTo(kind, anchor: .top) }
                            }
                        }
                    footerBar(now: now)
                }
                .padding(13)
                .frame(width: 364)
                .background {
                    if reduceTransparency {
                        Color(nsColor: .windowBackgroundColor)
                    } else {
                        Rectangle().fill(.ultraThinMaterial)
                    }
                }
            }
        }
        .task { await coordinator.popoverDidOpen() }
    }

    private var headerBar: some View {
        HStack(spacing: 7) {
            if Bundle.main.bundleURL.pathExtension == "app" {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            Text("TokenBar")
                .font(.system(size: 15, weight: .semibold))
            if coordinator.isRefreshing {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                    .accessibilityLabel("正在刷新")
            }

            Spacer(minLength: 0)

            Picker("排序", selection: $sortMode) {
                ForEach(PopoverSortMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 100)

            HStack(spacing: 1) {
                let visible = coordinator.settings.showFloatingHUD
                let side = coordinator.settings.hudDockEdge == .right ? "sidebar.right" : "sidebar.left"
                Button { coordinator.settings.showFloatingHUD.toggle() } label: {
                    Image(systemName: visible ? side : "rectangle.on.rectangle.slash")
                        .foregroundStyle(visible ? Color.accentColor : .secondary)
                }
                .accessibilityLabel(visible ? "隐藏侧边悬浮胶囊" : "显示侧边悬浮胶囊")
                .help(visible ? "隐藏侧边悬浮胶囊" : "显示侧边悬浮胶囊")

                Button {
                    Task { await coordinator.refreshAll(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .accessibilityLabel("刷新")
                .help("刷新 (⌘R)")

                Button { onOpenSettings(.general) } label: {
                    Image(systemName: "gearshape")
                }
                .keyboardShortcut(",", modifiers: .command)
                .accessibilityLabel("偏好设置")
                .help("偏好设置 (⌘,)")
            }
            .buttonStyle(.glassIcon)
        }
    }

    private func recommendationBanner(_ provider: ProviderKind, reason: String, action: @escaping () -> Void) -> some View {
        let tint = provider.adaptiveRingColor(for: scheme)
        return Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .medium))
                    .glassForeground(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("优先使用 \(provider.displayName)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .glassForeground(tint)
                    Text(reason.replacingOccurrences(of: "，剩余额度可以优先使用。", with: "。"))
                        .font(.system(size: 11.5))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .glassForeground(tint)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(
                LinearGradient(colors: [tint.opacity(0.15), tint.opacity(0.035)], startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .appleGlassCard()
        }
        .buttonStyle(.glassSurface)
        .accessibilityHint("展开\(provider.displayName)的额度详情")
    }

    private func visibleRecentReset(now: Date) -> ResetEvent? {
        guard let latest = coordinator.recentResetEvents.first,
              latest.id != dismissedResetEventID,
              now.timeIntervalSince(latest.detectedAt) < 1800 else { return nil }
        return latest
    }

    private func resetToast(_ event: ResetEvent) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            Text("\(event.provider.displayName) · \(event.windowLabel) 已重置")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                withAnimation(transition) { dismissedResetEventID = event.id }
            } label: {
                Image(systemName: "xmark").imageScale(.small)
            }
            .buttonStyle(.glassIcon)
            .accessibilityLabel("关闭重置提醒")
        }
        .padding(.leading, 10)
        .padding(.trailing, 3)
        .padding(.vertical, 3)
        .background(Color.green.opacity(0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func displayedSnapshots(_ order: [ProviderKind]) -> [ProviderSnapshot] {
        let base = coordinator.orderedSnapshots
        guard sortMode == .smart else { return base }
        return base.sorted { lhs, rhs in
            (order.firstIndex(of: lhs.provider) ?? Int.max) < (order.firstIndex(of: rhs.provider) ?? Int.max)
        }
    }

    @ViewBuilder
    private func cardsSection(now: Date, recommendation: SmartRecommendation) -> some View {
        let snapshots = displayedSnapshots(recommendation.rankedProviders)
        if snapshots.isEmpty {
            VStack(spacing: 10) {
                if coordinator.settings.enabledProviders.isEmpty {
                    Text("未启用订阅").font(.system(size: 13, weight: .medium))
                    Button("打开设置") { onOpenSettings(.providers) }.buttonStyle(.glassBordered)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .appleGlassCard()
        } else {
            let list = ScrollView(.vertical) {
                VStack(spacing: 9) {
                    ForEach(snapshots) { snapshot in
                        let kind = snapshot.provider
                        ProviderCardView(
                            coordinator: coordinator,
                            snapshot: snapshot,
                            now: now,
                            isExpanded: expandedProviders.contains(kind),
                            isRecommended: sortMode == .smart && recommendation.recommendedProvider == kind,
                            onToggleExpand: {
                                if !expandedProviders.insert(kind).inserted { expandedProviders.remove(kind) }
                            },
                            onRefresh: { Task { await coordinator.refresh(provider: kind) } },
                            onOpenWebLogin: onOpenWebLogin,
                            onOpenSettings: { onOpenSettings(.providers) }
                        )
                        .id(kind)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .animation(transition, value: sortMode)
            // Use the list's natural height for a short menu. A constrained menu
            // gets a flexible viewport while the toolbar and footer stay visible.
            ViewThatFits(in: .vertical) {
                list.frame(maxHeight: min(490, max(120, (NSScreen.main?.visibleFrame.height ?? 760) - 240)))
                    .fixedSize(horizontal: false, vertical: true)
                list
            }
        }
    }

    private func footerBar(now: Date) -> some View {
        HStack(spacing: 8) {
            if let updated = coordinator.lastUpdatedAt {
                Text("\(TokenBarPalette.relativeSyncText(from: updated, now: now))同步")
                    .font(.system(size: 11.5))
                    .glassForeground(.secondary)
            }
            Spacer()
            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(.glassPill)
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.leading, 4)
    }
}
