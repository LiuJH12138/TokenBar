import Foundation
import Observation
import ServiceManagement

/// All of TokenBar's preferences are accessed on the main actor, including untyped property-list values.
@MainActor public protocol KeyValueStore: AnyObject {
    func data(forKey key: String) -> Data?
    func bool(forKey key: String) -> Bool
    func double(forKey key: String) -> Double
    func integer(forKey key: String) -> Int
    func string(forKey key: String) -> String?
    func stringArray(forKey key: String) -> [String]?
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: KeyValueStore {}

@MainActor public final class InMemoryKeyValueStore: KeyValueStore {
    private var values: [String: Any] = [:]

    public init() {}

    public func data(forKey key: String) -> Data? { values[key] as? Data }
    public func bool(forKey key: String) -> Bool { (values[key] as? NSNumber)?.boolValue ?? false }
    public func double(forKey key: String) -> Double { (values[key] as? NSNumber)?.doubleValue ?? 0 }
    public func integer(forKey key: String) -> Int { (values[key] as? NSNumber)?.intValue ?? 0 }
    public func string(forKey key: String) -> String? { values[key] as? String }
    public func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    public func object(forKey key: String) -> Any? { values[key] }
    public func set(_ value: Any?, forKey key: String) { values[key] = value }
    public func removeObject(forKey key: String) { values[key] = nil }
}

/// A malformed record (including an unknown provider) must not invalidate its siblings.
struct StoredRecord<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// Encode once per burst of updates. An explicit flush also drains pending work on sleep or stop.
@MainActor final class CoalescedWrite {
    private var task: Task<Void, Never>?
    private var pending: (() -> Void)?

    func schedule(_ write: @escaping () -> Void) {
        pending = write
        guard task == nil else { return }
        task = Task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            flush()
        }
    }

    func flush() {
        task?.cancel()
        task = nil
        let write = pending
        pending = nil
        write?()
    }
}

@MainActor @Observable public final class AppSettings {
    @ObservationIgnored let defaults: any KeyValueStore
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
        didSet {
            defaults.set(showMenuBarExtra, forKey: "showMenuBarExtra")
            if !showMenuBarExtra && !showFloatingHUD { showFloatingHUD = true }
        }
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
    public private(set) var launchAtLoginRequiresApproval = false

    public init(defaults: any KeyValueStore = UserDefaults.standard) {
        self.defaults = defaults
        menuBarStyle = defaults.string(forKey: "menuBarStyle").flatMap(MenuBarDisplayStyle.init(rawValue:)) ?? .barsAndPercent
        let interval = defaults.integer(forKey: "refreshIntervalMinutes")
        refreshIntervalMinutes = Self.refreshIntervalOptions.contains(interval) ? interval : 5
        notifyOnReset = defaults.object(forKey: "notifyOnReset") as? Bool ?? true
        notifyOnLowQuota = defaults.object(forKey: "notifyOnLowQuota") as? Bool ?? true
        let threshold = defaults.object(forKey: "lowQuotaThresholdPercent") as? Double ?? 10
        lowQuotaThresholdPercent = threshold.isFinite ? min(100, max(0, threshold)) : 10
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
        launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        if !showFloatingHUD && !showMenuBarExtra { showFloatingHUD = true }
        refreshLaunchAtLoginStatus()
    }

    public func refreshLaunchAtLoginStatus() {
        guard Bundle.main.bundleURL.pathExtension == "app", loginTask == nil else { return }
        applyLoginStatus(SMAppService.mainApp.status)
    }

    func applyLoginStatus(_ status: SMAppService.Status) {
        readingService = true
        defer { readingService = false }
        launchAtLoginRequiresApproval = status == .requiresApproval
        let enabled = status == .enabled || launchAtLoginRequiresApproval
        if enabled != launchAtLogin { launchAtLogin = enabled }
        loginStatusMessage = launchAtLoginRequiresApproval ? "请在系统设置的登录项中允许 TokenBar。" : nil
    }

    private func updateLoginService() {
        guard loginTask == nil else { return }
        loginTask = Task {
            repeat {
                let desired = launchAtLogin
                let service = SMAppService.mainApp
                var failed = false
                do {
                    if desired { try service.register() }
                    else { try await service.unregister() }
                } catch {
                    failed = true
                }
                if launchAtLogin == desired {
                    applyLoginStatus(service.status)
                    if failed { loginStatusMessage = "登录项设置未生效，请检查系统设置中的登录项。" }
                    break
                }
            } while !Task.isCancelled
            loginTask = nil
        }
    }
}
