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
        hosting.sizingOptions = []
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: SettingsView.windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "TokenBar 设置"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.contentViewController = hosting
        win.setContentSize(SettingsView.windowSize)
        win.center()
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
    static let windowSize = NSSize(width: 540, height: 500)
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Namespace private var tabSelection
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
            tabBar
            GlassDivider()

            ScrollView {
                Group {
                    switch presentation.selectedTab {
                    case .general:
                        generalTab(settings: settings)
                    case .providers:
                        providersTab
                    case .notifications:
                        notificationsTab(settings: settings)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .id(presentation.selectedTab)
            .scrollBounceBehavior(.basedOnSize)

            GlassDivider()
            Text(versionLabel)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .glassForeground(.secondary)
                .frame(height: 29)
        }
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: coordinator.snapshots[.geminiWeb]) { _, _ in
            presentation.webSessionCleared = false
        }
        .task(id: presentation.webSessionCleared) {
            guard presentation.webSessionCleared else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            presentation.webSessionCleared = false
        }
    }

    private var versionLabel: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.1.0"
        let build = info?["CFBundleVersion"] as? String ?? "2"
        return "TokenBar  v\(version) (\(build))"
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                let selected = presentation.selectedTab == tab
                Button {
                    presentation.selectedTab = tab
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 19, weight: .medium))
                            .frame(height: 22)
                        Text(tab.rawValue)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected && contrast != .increased ? Color.accentColor : .primary)
                    .frame(width: 76, height: 55)
                    .background {
                        if selected {
                            Color.clear.appleGlassCard(cornerRadius: 13)
                                .matchedGeometryEffect(id: "tab", in: tabSelection)
                        }
                    }
                }
                .buttonStyle(.glassSurface)
                .accessibilityLabel(tab.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.88),
                   value: presentation.selectedTab)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.bar))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("设置类别")
    }

    // MARK: - General

    private func generalTab(settings: AppSettings) -> some View {
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: 16) {
            settingsGroup("显示方式") {
                settingSwitch("桌面侧边悬浮胶囊", isOn: $settings.showFloatingHUD,
                              hint: settings.showMenuBarExtra ? nil : "要隐藏悬浮条，请先开启菜单栏图标。")
                    .disabled(!settings.showMenuBarExtra)

                if settings.showFloatingHUD {
                    HStack(spacing: 8) {
                        Text("停靠边缘")
                        Spacer()
                        ForEach(HUDDockEdge.allCases, id: \.self) { edge in
                            let title = edge == .left ? "左侧" : "右侧"
                            PreviewChoice(title: "停靠\(title)", selected: settings.hudDockEdge == edge) {
                                settings.hudDockEdge = edge
                            } label: {
                                HStack(spacing: 9) {
                                    DesktopPreview(edge: edge)
                                    Text(title)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                            }
                        }
                    }
                    settingSwitch("常驻显示百分比", isOn: $settings.hudAlwaysShowPercent)
                }
                GlassDivider()
                settingSwitch("显示顶部菜单栏图标", isOn: $settings.showMenuBarExtra,
                              hint: settings.showFloatingHUD ? nil : "要隐藏菜单栏图标，请先开启悬浮条。")
                    .disabled(!settings.showFloatingHUD)

                if settings.showMenuBarExtra {
                    HStack(spacing: 8) {
                        ForEach(MenuBarDisplayStyle.allCases, id: \.self) { style in
                            PreviewChoice(title: style.title, selected: settings.menuBarStyle == style) {
                                settings.menuBarStyle = style
                            } label: {
                                VStack(spacing: 6) {
                                    MenuStylePreview(style: style)
                                    Text(style.title)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                            }
                        }
                    }
                }
            }

            settingsGroup("刷新与启动") {
                HStack {
                    Text("自动刷新")
                    Spacer()
                    Picker("刷新频率", selection: $settings.refreshIntervalMinutes) {
                        ForEach(AppSettings.refreshIntervalOptions, id: \.self) { minutes in
                            Text("每 \(minutes) 分钟").tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 118)
                }
                GlassDivider()
                settingSwitch("登录时自动启动", isOn: $settings.launchAtLogin)
                if let message = settings.loginStatusMessage {
                    Text(message)
                        .font(.system(size: 11.5))
                        .glassForeground(.orange)
                }
                if settings.launchAtLoginRequiresApproval {
                    Button("打开系统登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(.glassBordered)
                }
            }
        }
    }

    private func settingSwitch(_ title: String, isOn: Binding<Bool>, hint: String? = nil) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let hint {
                    Text(hint)
                        .font(.system(size: 11.5))
                        .glassForeground(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Providers

    private var providersTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            providerSettingsCard(kind: .chatgpt, sourceHint: "~/.codex/auth.json") {
                Button("检测连接", systemImage: "arrow.clockwise") {
                    Task { await coordinator.refresh(provider: .chatgpt) }
                }
            }

            providerSettingsCard(kind: .antigravity, sourceHint: "~/.local/bin/agy") {
                pathEditor("~/.local/bin/agy", label: "Antigravity CLI 路径", draft: $antigravityPathDraft,
                           choose: chooseAntigravityCLIFile, apply: applyAntigravityPath)
            }

            providerSettingsCard(kind: .geminiWeb, sourceHint: "gemini.google.com/usage") {
                HStack(spacing: 8) {
                    Button("登录 / 查看用量页", action: onOpenWebLogin)
                        .buttonStyle(.glassProminent)
                    Button("清除会话") {
                        clearingWebSession = true
                        Task {
                            await GeminiWebFetcher.shared.clearWebSession()
                            clearingWebSession = false
                            presentation.webSessionCleared = true
                            await coordinator.refreshAfterCredentialChange(provider: .geminiWeb)
                        }
                    }
                    if presentation.webSessionCleared {
                        Text("已清除").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                .disabled(clearingWebSession)
            }

            providerSettingsCard(kind: .geminiLocal, sourceHint: "旧版 Gemini CLI / Keychain") {
                pathEditor("~/.gemini/oauth_creds.json", label: "Gemini 凭证路径", draft: $geminiPathDraft,
                           choose: chooseGeminiCredsFile, apply: applyGeminiPath)
                keychainSection.onAppear { performKeychain(.read) }
            }
        }
        .buttonStyle(.glassBordered)
    }

    private func pathEditor(_ placeholder: String, label: String, draft: Binding<String>,
                            choose: @escaping () -> Void, apply: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            TextField(placeholder, text: draft)
                .accessibilityLabel(label)
                .onSubmit(apply)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5, design: .monospaced))
            Button("选择…", action: choose)
            Button("检测", action: apply)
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

    private func connectionBadge(_ status: ProviderAuthStatus?) -> some View {
        switch status {
        case .connected: GlassBadge(text: "已连接", tint: .green, symbol: "checkmark.circle.fill")
        case .needsAuth: GlassBadge(text: "待登录", tint: .orange, symbol: "person.crop.circle")
        case .degraded: GlassBadge(text: "受限", tint: .orange, symbol: "exclamationmark.triangle.fill")
        case .error: GlassBadge(text: "同步失败", tint: .red, symbol: "xmark.circle.fill")
        case nil: GlassBadge(text: coordinator.isRefreshing ? "检测中" : "未连接", tint: .orange, symbol: "clock")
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
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isEnabled = providerBinding(kind, settings: coordinator.settings)
        let snapshot = coordinator.snapshots[kind]
        return settingsGroup {
            HStack(spacing: 10) {
                ProviderBadge(provider: kind, size: 33)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.displayName).font(.system(size: 13, weight: .semibold))
                    Text(sourceHint)
                        .font(.system(size: 11, design: .monospaced))
                        .glassForeground(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if isEnabled.wrappedValue {
                    connectionBadge(snapshot?.status)
                }
                Toggle("启用 \(kind.displayName)", isOn: isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            if isEnabled.wrappedValue {
                GlassDivider()
                if let snapshot, snapshot.status != .connected, let message = snapshot.statusMessage {
                    Text(message)
                        .font(.system(size: 11.5))
                        .glassForeground(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content()
            }
        }
    }

    // MARK: - Notifications

    private func notificationsTab(settings: AppSettings) -> some View {
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: 16) {
            settingsGroup("额度提醒") {
                settingSwitch("重置回满提醒", isOn: $settings.notifyOnReset)
                GlassDivider()
                settingSwitch("低额度预警", isOn: $settings.notifyOnLowQuota)

                if settings.notifyOnLowQuota {
                    HStack(spacing: 14) {
                        Text("剩余额度阈值").foregroundStyle(.secondary)
                        Slider(value: $settings.lowQuotaThresholdPercent, in: 5...30, step: 5)
                            .accessibilityLabel("低额度预警阈值")
                            .accessibilityValue("\(Int(settings.lowQuotaThresholdPercent))%")
                        Text("\(Int(settings.lowQuotaThresholdPercent))%")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: settings.lowQuotaThresholdPercent)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }

            settingsGroup("通知测试") {
                HStack(spacing: 10) {
                    Button("发送测试通知", systemImage: "bell.badge") {
                        sendingNotification = true
                        notificationResult = nil
                        Task {
                            notificationResult = await coordinator.sendTestNotification()
                            sendingNotification = false
                        }
                    }
                    .buttonStyle(.glassBordered)
                    .disabled(sendingNotification)
                    .fixedSize()

                    if sendingNotification {
                        ProgressView().controlSize(.mini)
                    } else if let notificationResult {
                        notificationFeedback(notificationResult)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    @ViewBuilder
    private func notificationFeedback(_ result: NotificationDeliveryResult) -> some View {
        switch result {
        case .delivered:
            GlassBadge(text: "已发送", tint: .green, symbol: "checkmark.circle.fill")
        case .unauthorized:
            GlassBadge(text: "通知未授权", tint: .orange, symbol: "exclamationmark.triangle.fill")
            Button("打开通知设置") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.glassBordered)
        case .unsupportedEnvironment:
            Text("请以 TokenBar.app 形式运行后再试。")
        case .failed(let message):
            Text("发送失败，\(message)")
        }
    }

    private func settingsGroup<Content: View>(_ title: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        return VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.leading, 3)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .font(.system(size: 13))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .background {
                if reduceTransparency {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else {
                    shape.fill(.white.opacity(scheme == .dark ? 0.055 : 0.55))
                }
                shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.60 : 0.13), lineWidth: 0.5)
            }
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
