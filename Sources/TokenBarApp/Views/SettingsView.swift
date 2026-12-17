import AppKit
import ServiceManagement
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

@MainActor @Observable
final class SettingsPresentation {
    var selectedTab: SettingsTab = .general
    var webSessionCleared = false
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var presentation = SettingsPresentation()
    private weak var settings: AppSettings?

    func show(coordinator: QuotaCoordinator, initialTab: SettingsTab = .general, onOpenWebLogin: @escaping () -> Void) {
        presentation.selectedTab = initialTab
        if let existing = window {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        settings = coordinator.settings
        let rootView = SettingsView(
            coordinator: coordinator,
            presentation: presentation,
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

    func webLoginWillOpen() {
        presentation.webSessionCleared = false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        settings?.refreshLaunchAtLoginStatus()
    }

    func windowDidBecomeMain(_ notification: Notification) {
        settings?.refreshLaunchAtLoginStatus()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        settings = nil
        presentation = SettingsPresentation()
    }
}

struct SettingsView: View {
    let coordinator: QuotaCoordinator
    @Bindable var presentation: SettingsPresentation
    let onOpenWebLogin: () -> Void

    @State private var antigravityPathDraft: String
    @State private var geminiPathDraft: String
    @State private var keychainTokenInput = ""
    @State private var keychainFeedback: String?
    @State private var hasStoredKeychainToken: Bool?
    @State private var keychainBusy = false
    @State private var clearingWebSession = false
    @State private var sendingNotification = false
    @State private var notificationResult: NotificationDeliveryResult?

    init(coordinator: QuotaCoordinator, presentation: SettingsPresentation, onOpenWebLogin: @escaping () -> Void) {
        self.coordinator = coordinator
        self.presentation = presentation
        self.onOpenWebLogin = onOpenWebLogin
        _antigravityPathDraft = State(initialValue: coordinator.settings.customAntigravityCLIPath)
        _geminiPathDraft = State(initialValue: coordinator.settings.customGeminiCredsPath)
    }

    var body: some View {
        let settings = coordinator.settings

        VStack(spacing: 0) {
            Picker("设置类别", selection: $presentation.selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Label(tab.rawValue, systemImage: tab.symbol).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                Group {
                    switch presentation.selectedTab {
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
        .onChange(of: coordinator.snapshots[.geminiWeb]) { _, _ in
            presentation.webSessionCleared = false
        }
        .task(id: presentation.webSessionCleared) {
            guard presentation.webSessionCleared else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            presentation.webSessionCleared = false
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
                    .disabled(!settings.showMenuBarExtra)

                if !settings.showMenuBarExtra {
                    entryHint("要隐藏悬浮条，请先开启菜单栏图标。")
                }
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
                    .disabled(!settings.showFloatingHUD)

                if !settings.showFloatingHUD {
                    entryHint("要隐藏菜单栏图标，请先开启悬浮条。")
                }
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

                Toggle("登录时自动启动", isOn: $settings.launchAtLogin)
                    .toggleStyle(.switch)
                    .font(.system(size: 12.5, weight: .medium))

                if let msg = settings.loginStatusMessage {
                    Text(msg)
                        .font(.system(size: 11))
                        .glassForeground(Color(nsColor: .systemOrange))
                }
                if settings.launchAtLoginRequiresApproval {
                    Button("打开系统登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                        .controlSize(.small)
                }
            }
        }
    }

    private func entryHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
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
        .accessibilityLabel(style.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                Text("88·62·100")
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
        VStack(alignment: .leading, spacing: 10) {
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
                        TextField("~/.local/bin/agy", text: $antigravityPathDraft)
                            .accessibilityLabel("Antigravity CLI 路径")
                            .onSubmit { applyAntigravityPath() }
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))

                        Button("选择…") {
                            chooseAntigravityCLIFile()
                        }
                        .controlSize(.small)

                        Button("检测") { applyAntigravityPath() }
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
                    Button("登录 / 查看用量页", action: onOpenWebLogin)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(clearingWebSession)

                    Button("清除会话") {
                        clearingWebSession = true
                        Task {
                            await GeminiWebFetcher.shared.clearWebSession()
                            clearingWebSession = false
                            presentation.webSessionCleared = true
                            await coordinator.refreshAfterCredentialChange(provider: .geminiWeb)
                        }
                    }
                    .controlSize(.small)
                    .disabled(clearingWebSession)

                    Spacer()

                    if presentation.webSessionCleared {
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
                        TextField("~/.gemini/oauth_creds.json", text: $geminiPathDraft)
                            .accessibilityLabel("Gemini 凭证路径")
                            .onSubmit { applyGeminiPath() }
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))

                        Button("选择…") { chooseGeminiCredsFile() }
                            .controlSize(.small)
                        Button("检测") { applyGeminiPath() }
                            .controlSize(.small)
                    }
                    statusDotLabel(for: .geminiLocal)

                    keychainSection
                        .onAppear { performKeychain(.read) }
                }
            }
        }
    }

    private var keychainSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SecureField("OAuth Access Token", text: $keychainTokenInput)
                    .accessibilityLabel("Gemini OAuth Access Token")
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                let trimmed = keychainTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                Button("保存") { performKeychain(.save(trimmed)) }
                    .controlSize(.small)
                    .disabled(trimmed.isEmpty)
                if hasStoredKeychainToken == true {
                    Button("清除", role: .destructive) { performKeychain(.delete) }
                        .controlSize(.small)
                }
            }
            .disabled(keychainBusy)

            HStack(spacing: 6) {
                if keychainBusy {
                    ProgressView().controlSize(.mini)
                    Text("正在访问钥匙串…")
                } else if let keychainFeedback {
                    Text(keychainFeedback)
                        .fixedSize(horizontal: false, vertical: true)
                    if hasStoredKeychainToken == nil {
                        Button("重试") { performKeychain(.read) }.controlSize(.small)
                    }
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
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

                Toggle("启用 \(kind.displayName)", isOn: isEnabled)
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
                            .accessibilityLabel("低额度预警阈值")
                            .accessibilityValue("\(Int(settings.lowQuotaThresholdPercent))%")
                        Text("\(Int(settings.lowQuotaThresholdPercent))%")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }

            HStack(spacing: 10) {
                Button("发送测试通知") {
                    sendingNotification = true
                    notificationResult = nil
                    Task {
                        notificationResult = await coordinator.sendTestNotification()
                        sendingNotification = false
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(sendingNotification)

                if sendingNotification {
                    ProgressView().controlSize(.mini)
                } else if let notificationResult {
                    notificationFeedback(notificationResult)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private func notificationFeedback(_ result: NotificationDeliveryResult) -> some View {
        switch result {
        case .delivered:
            Text("已发送")
        case .unauthorized:
            Text("通知未授权")
            Button("打开通知设置") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            .controlSize(.small)
        case .unsupportedEnvironment:
            Text("请以 TokenBar.app 形式运行后再试。")
        case .failed(let message):
            Text("发送失败，\(message)")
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

    // A changed path triggers the coordinator's settings observer. Only an unchanged path needs a manual retry.
    private func applyAntigravityPath() {
        antigravityPathDraft = antigravityPathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if coordinator.settings.customAntigravityCLIPath != antigravityPathDraft {
            coordinator.settings.customAntigravityCLIPath = antigravityPathDraft
        } else {
            Task { await coordinator.refresh(provider: .antigravity) }
        }
    }

    private func applyGeminiPath() {
        geminiPathDraft = geminiPathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if coordinator.settings.customGeminiCredsPath != geminiPathDraft {
            coordinator.settings.customGeminiCredsPath = geminiPathDraft
        } else {
            Task { await coordinator.refresh(provider: .geminiLocal) }
        }
    }

    private func chooseAntigravityCLIFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL.homeDirectory.appending(path: ".local/bin")
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            antigravityPathDraft = url.path
            applyAntigravityPath()
        }
    }

    private func chooseGeminiCredsFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.allowedContentTypes = [.json]
        panel.directoryURL = URL.homeDirectory.appending(path: ".gemini")
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            geminiPathDraft = url.path
            applyGeminiPath()
        }
    }

    private enum KeychainOperation: Sendable {
        case read, save(String), delete

        var action: String {
            switch self {
            case .read: "读取"
            case .save: "保存"
            case .delete: "清除"
            }
        }
    }

    private func performKeychain(_ operation: KeychainOperation) {
        guard !keychainBusy else { return }
        keychainBusy = true
        Task { @MainActor in
            defer { keychainBusy = false }
            do {
                // Only the presence of a credential crosses back to the UI.
                let stored = try await Task.detached(priority: .userInitiated) {
                    let store = KeychainStore()
                    switch operation {
                    case .read: return try store.readToken() != nil
                    case .save(let token):
                        try store.saveToken(token)
                        return true
                    case .delete:
                        try store.deleteToken()
                        return false
                    }
                }.value
                hasStoredKeychainToken = stored
                if case .read = operation {
                    keychainFeedback = stored ? "钥匙串已保存 Token" : "钥匙串未保存 Token"
                } else {
                    keychainTokenInput = ""
                    keychainFeedback = stored ? "已保存到钥匙串" : "已从钥匙串清除"
                    Task { await coordinator.refreshAfterCredentialChange(provider: .geminiLocal) }
                }
            } catch {
                if case .read = operation { hasStoredKeychainToken = nil }
                keychainFeedback = "钥匙串\(operation.action)失败，\(error.localizedDescription)"
            }
        }
    }
}
