import Foundation
import Observation
import ServiceManagement

@MainActor @Observable public final class AppSettings {
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private var loginTask: Task<Void, Never>?
    @ObservationIgnored private var readingService = false

    public var menuBarStyle: MenuBarDisplayStyle {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: "menuBarStyle") }
    }
    public static let refreshIntervalOptions = [2, 5, 10, 15]
    public var refreshIntervalMinutes: Int {
        didSet {
            if !Self.refreshIntervalOptions.contains(refreshIntervalMinutes) { refreshIntervalMinutes = 5 }
            defaults.set(refreshIntervalMinutes, forKey: "refreshIntervalMinutes")
        }
    }
    public var notifyOnReset: Bool { didSet { defaults.set(notifyOnReset, forKey: "notifyOnReset") } }
    public var notifyOnLowQuota: Bool { didSet { defaults.set(notifyOnLowQuota, forKey: "notifyOnLowQuota") } }
    public var lowQuotaThresholdPercent: Double {
        didSet {
            if !(0...100).contains(lowQuotaThresholdPercent) {
                lowQuotaThresholdPercent = lowQuotaThresholdPercent.isFinite ? min(100, max(0, lowQuotaThresholdPercent)) : 10
            }
            defaults.set(lowQuotaThresholdPercent, forKey: "lowQuotaThresholdPercent")
        }
    }
    public static let defaultEnabledProviders: Set<ProviderKind> = [.chatgpt, .antigravity, .geminiWeb]
    public var enabledProviders: Set<ProviderKind> {
        didSet { defaults.set(enabledProviders.map(\.rawValue).sorted(), forKey: "enabledProviders") }
    }
    public var customAntigravityCLIPath: String {
        didSet { defaults.set(customAntigravityCLIPath, forKey: "customAntigravityCLIPath") }
    }
    public var customGeminiCredsPath: String {
        didSet { defaults.set(customGeminiCredsPath, forKey: "customGeminiCredsPath") }
    }
    public var showFloatingHUD: Bool {
        didSet {
            defaults.set(showFloatingHUD, forKey: "showFloatingHUD")
            if !showFloatingHUD && !showMenuBarExtra {
                showMenuBarExtra = true
            }
        }
    }
    public var showMenuBarExtra: Bool {
        didSet { defaults.set(showMenuBarExtra, forKey: "showMenuBarExtra") }
    }
    public var hudDockEdge: HUDDockEdge {
        didSet { defaults.set(hudDockEdge.rawValue, forKey: "hudDockEdge") }
    }
    public var hudAlwaysShowPercent: Bool {
        didSet { defaults.set(hudAlwaysShowPercent, forKey: "hudAlwaysShowPercent") }
    }
    public var hudVerticalRatio: Double {
        didSet {
            let clamped = hudVerticalRatio.isFinite ? min(0.92, max(0.08, hudVerticalRatio)) : 0.38
            if clamped != hudVerticalRatio { hudVerticalRatio = clamped }
            defaults.set(hudVerticalRatio, forKey: "hudVerticalRatio")
        }
    }
    public var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: "launchAtLogin")
            if !readingService && launchAtLogin != oldValue && Bundle.main.bundleURL.pathExtension == "app" {
                updateLoginService()
            }
        }
    }
    public private(set) var loginStatusMessage: String?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        menuBarStyle = defaults.string(forKey: "menuBarStyle").flatMap(MenuBarDisplayStyle.init(rawValue:)) ?? .barsAndPercent
        let interval = defaults.integer(forKey: "refreshIntervalMinutes")
        refreshIntervalMinutes = Self.refreshIntervalOptions.contains(interval) ? interval : 5
        notifyOnReset = defaults.object(forKey: "notifyOnReset") as? Bool ?? true
        notifyOnLowQuota = defaults.object(forKey: "notifyOnLowQuota") as? Bool ?? true
        lowQuotaThresholdPercent = min(100, max(0, defaults.object(forKey: "lowQuotaThresholdPercent") as? Double ?? 10))
        enabledProviders = defaults.stringArray(forKey: "enabledProviders").map { Set($0.compactMap(ProviderKind.init(rawValue:))) }
            ?? Self.defaultEnabledProviders
        customAntigravityCLIPath = defaults.string(forKey: "customAntigravityCLIPath") ?? ""
        customGeminiCredsPath = defaults.string(forKey: "customGeminiCredsPath") ?? ""
        showFloatingHUD = defaults.object(forKey: "showFloatingHUD") as? Bool ?? true
        showMenuBarExtra = defaults.object(forKey: "showMenuBarExtra") as? Bool ?? false
        hudDockEdge = defaults.string(forKey: "hudDockEdge").flatMap(HUDDockEdge.init(rawValue:)) ?? .left
        hudAlwaysShowPercent = defaults.object(forKey: "hudAlwaysShowPercent") as? Bool ?? false
        let rawRatio = defaults.object(forKey: "hudVerticalRatio") as? Double ?? 0.38
        hudVerticalRatio = rawRatio.isFinite ? min(0.92, max(0.08, rawRatio)) : 0.38
        if Bundle.main.bundleURL.pathExtension == "app" {
            let status = SMAppService.mainApp.status
            launchAtLogin = status == .enabled || status == .requiresApproval
            loginStatusMessage = status == .requiresApproval ? "请在系统设置的登录项中允许 TokenBar。" : nil
        } else {
            launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        }
    }

    private func updateLoginService() {
        guard loginTask == nil else { return }
        loginTask = Task {
            repeat {
                let desired = launchAtLogin
                let service = SMAppService.mainApp
                do {
                    if desired { try service.register() }
                    else { try await service.unregister() }
                    loginStatusMessage = service.status == .requiresApproval ? "请在系统设置的登录项中允许 TokenBar。" : nil
                } catch {
                    loginStatusMessage = "登录项设置未生效，请检查系统设置中的登录项。"
                }
                if launchAtLogin == desired {
                    readingService = true
                    launchAtLogin = service.status == .enabled || service.status == .requiresApproval
                    readingService = false
                    break
                }
            } while !Task.isCancelled
            loginTask = nil
        }
    }
}
