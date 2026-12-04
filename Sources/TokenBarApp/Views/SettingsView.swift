import AppKit
import SwiftUI
import TokenBarCore
import UniformTypeIdentifiers

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "通用"
    case providers = "订阅源"
    case notifications = "通知"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .providers: "square.stack.3d.up"
        case .notifications: "bell"
        }
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show(coordinator: QuotaCoordinator, initialTab: SettingsTab = .general, onOpenWebLogin: @escaping () -> Void) {
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsView(
            coordinator: coordinator,
            initialTab: initialTab,
            onOpenWebLogin: onOpenWebLogin
        )
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 420),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "TokenBar"
        win.center()
        win.contentViewController = hosting
        win.delegate = self
        win.isReleasedWhenClosed = false
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

struct SettingsView: View {
    let coordinator: QuotaCoordinator
    let onOpenWebLogin: () -> Void

    @State private var selectedTab: SettingsTab
    @State private var keychainTokenInput = ""
    @State private var keychainFeedback: String?
    @State private var hasStoredKeychainToken = false
    @State private var webSessionCleared = false
    @State private var testNotificationSent = false

    init(coordinator: QuotaCoordinator, initialTab: SettingsTab = .general, onOpenWebLogin: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onOpenWebLogin = onOpenWebLogin
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        @Bindable var settings = coordinator.settings

        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Label(tab.rawValue, systemImage: tab.symbol).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                Group {
                    switch selectedTab {
                    case .general:
                        generalTab(settings: settings)
                    case .providers:
                        providersTab(settings: settings)
                    case .notifications:
                        notificationsTab(settings: settings)
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 470, height: 420)
        .onAppear {
            hasStoredKeychainToken = (try? KeychainStore().readToken()) != nil
        }
    }

    // MARK: - General

    private func generalTab(settings: AppSettings) -> some View {
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: 14) {
            settingsGroup {
                Toggle("桌面侧边悬浮胶囊", isOn: $settings.showFloatingHUD)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5, weight: .medium))

                if settings.showFloatingHUD {
                    Divider().opacity(0.45)

                    HStack {
                        Text("停靠边缘")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("停靠边缘", selection: $settings.hudDockEdge) {
                            Text("左侧").tag(HUDDockEdge.left)
                            Text("右侧").tag(HUDDockEdge.right)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 140)
                    }

                    Toggle("常驻显示百分比", isOn: $settings.hudAlwaysShowPercent)
                        .toggleStyle(.switch)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            settingsGroup {
                Toggle("显示顶部菜单栏图标", isOn: $settings.showMenuBarExtra)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5, weight: .medium))

                if settings.showMenuBarExtra {
                    Divider().opacity(0.45)

                    HStack(spacing: 8) {
                        ForEach(MenuBarDisplayStyle.allCases, id: \.self) { style in
                            menuBarStyleChip(style: style, selected: settings.menuBarStyle == style) {
                                settings.menuBarStyle = style
                            }
                        }
                    }
                }
            }

            settingsGroup {
                HStack {
                    Text("自动刷新")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Picker("刷新频率", selection: $settings.refreshIntervalMinutes) {
                        ForEach(AppSettings.refreshIntervalOptions, id: \.self) { minutes in
                            Text("每 \(minutes) 分钟").tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }

                Divider().opacity(0.45)

                Toggle("开机自动启动", isOn: $settings.launchAtLogin)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5, weight: .medium))

                if let msg = settings.loginStatusMessage {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                }
            }
        }
    }

    private func menuBarStyleChip(style: MenuBarDisplayStyle, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                menuBarMiniPreview(style: style)
                    .frame(height: 22)
                Text(style.title)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.03))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor.opacity(0.50) : Color.primary.opacity(0.07), lineWidth: 1)
                    }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func menuBarMiniPreview(style: MenuBarDisplayStyle) -> some View {
        switch style {
        case .barsOnly:
            VStack(spacing: 2.5) {
                miniPreviewBar(fraction: 0.88, color: Color(nsColor: .systemGreen))
                miniPreviewBar(fraction: 0.62, color: Color(nsColor: .systemPurple))
                miniPreviewBar(fraction: 1.0, color: Color(nsColor: .systemIndigo))
            }
            .frame(width: 22)
        case .barsAndPercent:
            HStack(spacing: 5) {
                VStack(spacing: 2.5) {
                    miniPreviewBar(fraction: 0.88, color: Color(nsColor: .systemGreen))
                    miniPreviewBar(fraction: 0.62, color: Color(nsColor: .systemPurple))
                    miniPreviewBar(fraction: 1.0, color: Color(nsColor: .systemIndigo))
                }
                .frame(width: 16)
                Text("94·62")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            }
        case .iconOnly:
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.system(size: 13, weight: .medium))
        }
    }

    private func miniPreviewBar(fraction: CGFloat, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.16))
                Capsule().fill(color).frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: 2.5)
    }

    // MARK: - Providers

    private func providersTab(settings: AppSettings) -> some View {
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: 10) {
            providerSettingsCard(
                kind: .chatgpt,
                sourceHint: "~/.codex/auth.json",
                isEnabled: providerBinding(.chatgpt, settings: settings)
            ) {
                HStack {
                    statusDotLabel(for: .chatgpt)
                    Spacer()
                    Button("检测") {
                        Task { await coordinator.refresh(provider: .chatgpt) }
                    }
                    .controlSize(.small)
                }
            }

            providerSettingsCard(
                kind: .antigravity,
                sourceHint: "~/.local/bin/agy",
                isEnabled: providerBinding(.antigravity, settings: settings)
            ) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        TextField("~/.local/bin/agy", text: $settings.customAntigravityCLIPath)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))

                        Button("选择…") {
                            chooseAntigravityCLIFile(settings: settings)
                        }
                        .controlSize(.small)

                        Button("检测") {
                            Task { await coordinator.refresh(provider: .antigravity) }
                        }
                        .controlSize(.small)
                    }
                    statusDotLabel(for: .antigravity)
                }
            }

            providerSettingsCard(
                kind: .geminiWeb,
                sourceHint: "gemini.google.com/usage",
                isEnabled: providerBinding(.geminiWeb, settings: settings)
            ) {
                HStack(spacing: 8) {
                    Button("登录 / 查看用量页") {
                        onOpenWebLogin()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("清除会话") {
                        Task {
                            await GeminiWebFetcher.shared.clearWebSession()
                            webSessionCleared = true
                            await coordinator.refresh(provider: .geminiWeb)
                        }
                    }
                    .controlSize(.small)

                    Spacer()

                    if webSessionCleared {
                        Text("已清除")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else {
                        statusDotLabel(for: .geminiWeb)
                    }
                }
            }

            providerSettingsCard(
                kind: .geminiLocal,
                sourceHint: "旧版 Gemini CLI / Keychain",
                isEnabled: providerBinding(.geminiLocal, settings: settings)
            ) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        TextField("~/.gemini/oauth_creds.json", text: $settings.customGeminiCredsPath)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))

                        Button("选择…") {
                            chooseGeminiCredsFile(settings: settings)
                        }
                        .controlSize(.small)
                    }

                    HStack(spacing: 6) {
                        SecureField(hasStoredKeychainToken ? "已保存钥匙串 Token" : "OAuth Access Token", text: $keychainTokenInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))

                        Button("保存") { saveKeychainToken() }
                            .controlSize(.small)
                            .disabled(keychainTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if hasStoredKeychainToken {
                            Button("清除", role: .destructive) { deleteKeychainToken() }
                                .controlSize(.small)
                        }
                    }

                    if let feedback = keychainFeedback {
                        Text(feedback)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func statusDotLabel(for kind: ProviderKind) -> some View {
        let snap = coordinator.snapshots[kind]
        let connected = snap?.status == .connected
        return HStack(spacing: 5) {
            Circle()
                .fill(connected ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                .frame(width: 6, height: 6)
            Text(connected ? "已连接" : (snap?.statusMessage ?? "未连接"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func providerBinding(_ kind: ProviderKind, settings: AppSettings) -> Binding<Bool> {
        Binding(
            get: { settings.enabledProviders.contains(kind) },
            set: { enabled in
                var copy = settings.enabledProviders
                if enabled { copy.insert(kind) } else { copy.remove(kind) }
                settings.enabledProviders = copy
            }
        )
    }

    private func providerSettingsCard<Content: View>(
        kind: ProviderKind,
        sourceHint: String,
        isEnabled: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(kind.accentColor.opacity(0.13))
                        .frame(width: 25, height: 25)
                    ProviderBrandIcon(provider: kind, size: 14)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(sourceHint)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                Toggle("", isOn: isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            if isEnabled.wrappedValue {
                Divider().opacity(0.45)
                content()
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.6)
        }
    }

    // MARK: - Notifications

    private func notificationsTab(settings: AppSettings) -> some View {
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: 14) {
            settingsGroup {
                Toggle("重置回满提醒", isOn: $settings.notifyOnReset)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5, weight: .medium))

                Divider().opacity(0.45)

                Toggle("低额度预警", isOn: $settings.notifyOnLowQuota)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5, weight: .medium))

                if settings.notifyOnLowQuota {
                    HStack(spacing: 10) {
                        Text("阈值")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Slider(value: $settings.lowQuotaThresholdPercent, in: 5...30, step: 5)
                        Text("\(Int(settings.lowQuotaThresholdPercent))%")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }

            HStack(spacing: 10) {
                Button("发送测试通知") {
                    Task {
                        await coordinator.sendTestNotification()
                        testNotificationSent = true
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if testNotificationSent {
                    Text("已发送")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private func settingsGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.6)
        }
    }

    private func chooseAntigravityCLIFile(settings: AppSettings) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL.homeDirectory.appending(path: ".local/bin")
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            settings.customAntigravityCLIPath = url.path
            Task { await coordinator.refresh(provider: .antigravity) }
        }
    }

    private func chooseGeminiCredsFile(settings: AppSettings) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.allowedContentTypes = [.json]
        panel.directoryURL = URL.homeDirectory.appending(path: ".gemini")
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            settings.customGeminiCredsPath = url.path
            Task { await coordinator.refresh(provider: .geminiLocal) }
        }
    }

    private func saveKeychainToken() {
        let trimmed = keychainTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try KeychainStore().saveToken(trimmed)
            keychainTokenInput = ""
            hasStoredKeychainToken = true
            keychainFeedback = "已保存"
            Task { await coordinator.refresh(provider: .geminiLocal) }
        } catch {
            keychainFeedback = "写入失败"
        }
    }

    private func deleteKeychainToken() {
        do {
            try KeychainStore().deleteToken()
            hasStoredKeychainToken = false
            keychainFeedback = "已清除"
            Task { await coordinator.refresh(provider: .geminiLocal) }
        } catch {
            keychainFeedback = "清除失败"
        }
    }
}
