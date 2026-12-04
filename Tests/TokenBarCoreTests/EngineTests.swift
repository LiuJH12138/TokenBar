import AppKit
import Foundation
import Testing
@testable import TokenBarCore

private let instant = Date(timeIntervalSince1970: 1_800_000_000)

private func window(_ remaining: Double, seconds: Double? = nil, duration: Double? = 36_000,
                    id: String = "primary", blocked: Bool = false) -> QuotaWindow {
    QuotaWindow(id: id, label: "测试额度", usedPercent: 100 - remaining, windowDurationSeconds: duration,
                resetAt: seconds.map(instant.addingTimeInterval), isLimitReached: blocked)
}

private func snapshot(_ windows: [QuotaWindow], kind: ProviderKind = .chatgpt,
                      status: ProviderAuthStatus = .connected, account: String? = nil) -> ProviderSnapshot {
    ProviderSnapshot(provider: kind, accountLabel: account, status: status, sourceDescription: "fixture", windows: windows, fetchedAt: instant)
}

@Test func paceAndCountdown() {
    #expect(window(80, seconds: 10_800).paceStatus(now: instant) == .comfortable)
    #expect(window(50, seconds: 18_000).paceStatus(now: instant) == .onTrack)
    #expect(window(10, seconds: 18_000).paceStatus(now: instant) == .burningFast)
    #expect(window(20, seconds: 7200).paceStatus(now: instant) == .expiringUnused)
    #expect(window(0, seconds: 120).paceStatus(now: instant) == .exhausted)
    #expect(window(90, seconds: 120, blocked: true).paceStatus(now: instant) == .exhausted)
    #expect(window(90).paceStatus(now: instant) == .unknown)
    #expect(window(50, seconds: -2).timeRemainingFraction(now: instant) == 0)
    #expect(window(50, seconds: 40_000).timeRemainingFraction(now: instant) == 1)
    #expect(window(50, seconds: 18_000).timeRemainingFraction(now: instant) == 0.5)
    #expect(window(50, seconds: 18_000, duration: nil).timeRemainingFraction(now: instant) == nil)
    #expect(window(50, seconds: 2520).formattedCountdown(now: instant) == "42m 后重置")
    #expect(window(50, seconds: 8040).formattedCountdown(now: instant) == "2h 14m 后重置")
    #expect(window(50, seconds: 273600).formattedCountdown(now: instant) == "3天 4h 后重置")
    #expect(window(50, seconds: 20).formattedCountdown(now: instant) == "即将重置")
    #expect(window(120).remainingPercent == 100)
    #expect(window(-2).remainingPercent == 0)
    #expect(window(50).formattedResetClock() == nil)
    #expect(QuotaWindow(id: "p", label: "", usedPercent: 3, resetAt: .now).formattedResetClock()?.contains("今天") == true)
}

@Test func recommendationRanking() {
    let abundant = snapshot([window(95, seconds: 24_000)])
    let expiring = snapshot([window(30, seconds: 2500)], kind: .geminiWeb)
    let exhausted = snapshot([window(0, seconds: 1200)], kind: .geminiLocal)
    let rec = SmartRecommendationEngine.recommend(from: [abundant, exhausted, expiring], now: instant)
    #expect(rec.recommendedProvider == .geminiWeb)
    #expect(rec.rankedProviders == [.geminiWeb, .chatgpt])
    #expect(rec.headline.contains("重置"))
    #expect(SmartRecommendationEngine.recommend(from: [exhausted], now: instant).recommendedProvider == nil)
    let denied = snapshot([window(100)], kind: .geminiWeb, status: .needsAuth)
    #expect(SmartRecommendationEngine.recommend(from: [denied, abundant], now: instant).recommendedProvider == .chatgpt)
    let local = snapshot([window(0, id: "pro"), window(50, id: "flash")], kind: .geminiLocal)
    #expect(SmartRecommendationEngine.recommend(from: [local], now: instant).recommendedProvider == .geminiLocal)
    let antigravityMixed = snapshot([
        QuotaWindow(id: "gemini-5h", label: "Gemini · 5 小时", usedPercent: 100, isLimitReached: true),
        QuotaWindow(id: "gemini-weekly", label: "Gemini · 7 天", usedPercent: 50),
        QuotaWindow(id: "3p-5h", label: "Claude / GPT · 5 小时", usedPercent: 10),
        QuotaWindow(id: "3p-weekly", label: "Claude / GPT · 7 天", usedPercent: 20)
    ], kind: .antigravity)
    #expect(SmartRecommendationEngine.recommend(from: [antigravityMixed], now: instant).recommendedProvider == .antigravity)
}

@MainActor private func withDefaults(_ test: (UserDefaults) async throws -> Void) async rethrows {
    let suite = "TokenBar.tests.\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    try await test(defaults)
}

@MainActor @Test func persistentResetDeduplication() async {
    await withDefaults { defaults in
        let first = ResetDetector(defaults: defaults)
        let low = snapshot([window(60, seconds: 3600)])
        let high = snapshot([window(100, seconds: 3600)])
        #expect(first.detect(in: low, now: instant).isEmpty)
        let restored = ResetDetector(defaults: defaults)
        let events = restored.detect(in: high, now: instant)
        #expect(events.count == 1)
        #expect(events.first?.previousRemainingPercent == 60)
        #expect(events.first?.currentRemainingPercent == 100)
        #expect(restored.detect(in: high, now: instant).isEmpty)
        let relaunched = ResetDetector(defaults: defaults)
        #expect(relaunched.detect(in: low, now: instant).isEmpty)
        #expect(relaunched.detect(in: high, now: instant).isEmpty)
        #expect(relaunched.detect(in: low, now: instant).isEmpty)
        #expect(relaunched.detect(in: snapshot([window(100, seconds: 7200)]), now: instant).count == 1)
    }
}

@Test(arguments: [
    (94.0, 98.0, 60.0, 60.0, true),
    (94, 98, 600, 1201, true),
    (94, 98, 600, 1200, false),
    (95, 100, 0, 1800, false),
    (80, 97, 0, 1800, false),
    (100, 100, 0, 1800, false)
])
@MainActor func resetBoundaries(example: (Double, Double, Double, Double, Bool)) async {
    await withDefaults { defaults in
        let detector = ResetDetector(defaults: defaults)
        _ = detector.detect(in: snapshot([window(example.0, seconds: example.2)]), now: instant)
        let result = detector.detect(in: snapshot([window(example.1, seconds: example.3)]), now: instant)
        #expect((result.count == 1) == example.4)
    }
}

@MainActor @Test func accountSwitchDoesNotNotify() async {
    await withDefaults { defaults in
        let detector = ResetDetector(defaults: defaults)
        _ = detector.detect(in: snapshot([window(30)], account: "a"), now: instant)
        #expect(detector.detect(in: snapshot([window(100)], account: "b"), now: instant).isEmpty)
    }
}

@MainActor @Test func persistentSettings() async {
    await withDefaults { defaults in
        let settings = AppSettings(defaults: defaults)
        #expect(settings.notifyOnReset && settings.notifyOnLowQuota)
        #expect(settings.lowQuotaThresholdPercent == 10)
        #expect(settings.refreshIntervalMinutes == 5)
        #expect(settings.enabledProviders == AppSettings.defaultEnabledProviders)
        #expect(settings.menuBarStyle == .barsAndPercent)
        #expect(settings.showFloatingHUD)
        #expect(!settings.showMenuBarExtra)
        #expect(settings.hudDockEdge == .left)
        #expect(!settings.hudAlwaysShowPercent)
        settings.refreshIntervalMinutes = 2
        settings.notifyOnReset = false
        settings.enabledProviders = []
        settings.menuBarStyle = .iconOnly
        settings.showFloatingHUD = false
        #expect(settings.showMenuBarExtra) // auto-enabled so app remains reachable
        settings.hudDockEdge = .right
        settings.hudAlwaysShowPercent = true
        settings.hudVerticalRatio = 0.65
        settings.customAntigravityCLIPath = "/fixture/agy"
        settings.customGeminiCredsPath = "/fixture/gemini.json"
        settings.lowQuotaThresholdPercent = 6
        let loaded = AppSettings(defaults: defaults)
        #expect(loaded.refreshIntervalMinutes == 2)
        #expect(!loaded.notifyOnReset)
        #expect(loaded.enabledProviders.isEmpty)
        #expect(loaded.menuBarStyle == .iconOnly)
        #expect(!loaded.showFloatingHUD)
        #expect(loaded.showMenuBarExtra)
        #expect(loaded.hudDockEdge == .right)
        #expect(loaded.hudAlwaysShowPercent)
        #expect(abs(loaded.hudVerticalRatio - 0.65) < 0.001)
        #expect(loaded.lowQuotaThresholdPercent == 6)
        loaded.lowQuotaThresholdPercent = .nan
        #expect(loaded.lowQuotaThresholdPercent == 10)
        loaded.lowQuotaThresholdPercent = -1
        #expect(loaded.lowQuotaThresholdPercent == 0)
        #expect(loaded.customAntigravityCLIPath == "/fixture/agy")
        #expect(loaded.customGeminiCredsPath == "/fixture/gemini.json")
        loaded.refreshIntervalMinutes = 0
        #expect(loaded.refreshIntervalMinutes == 5)
    }
}

private actor TestProvider: QuotaProvider {
    nonisolated let kind: ProviderKind
    private let values: [ProviderSnapshot]
    private(set) var calls = 0

    init(_ values: [ProviderSnapshot]) {
        self.values = values
        self.kind = values[0].provider
    }

    func fetchSnapshot() async -> ProviderSnapshot {
        let value = values[min(calls, values.count - 1)]
        calls += 1
        return value
    }
}

@MainActor @Test func coordinatorRefreshesAndDebounces() async {
    await withDefaults { defaults in
        let settings = AppSettings(defaults: defaults)
        settings.notifyOnReset = false
        settings.notifyOnLowQuota = false
        settings.enabledProviders = [.chatgpt]
        let chat = TestProvider([snapshot([window(50)]), snapshot([window(100)])])
        let web = TestProvider([snapshot([window(25)], kind: .geminiWeb)])
        let coordinator = QuotaCoordinator(settings: settings, providers: [web, chat])
        await coordinator.refreshAll()
        await coordinator.popoverDidOpen()
        #expect(await chat.calls == 1)
        #expect(await web.calls == 0)
        #expect(coordinator.orderedSnapshots.map(\.provider) == [.chatgpt])
        #expect(coordinator.recommendation.recommendedProvider == .chatgpt)
        #expect(coordinator.lastUpdatedAt != nil)
        await coordinator.refresh(provider: .chatgpt)
        #expect(coordinator.recentResetEvents.count == 1)
        #expect(!coordinator.isRefreshing)
        coordinator.stop()
    }
}

@MainActor @Test func targetedResetAndWorkspaceWake() async throws {
    try await withDefaults { defaults in
        let settings = AppSettings(defaults: defaults)
        settings.notifyOnReset = false
        settings.notifyOnLowQuota = false
        let resetAt = Date.now.addingTimeInterval(-9.8)
        let beforeReset = ProviderSnapshot(provider: .chatgpt, status: .connected, sourceDescription: "",
            windows: [QuotaWindow(id: "primary", label: "", usedPercent: 45, resetAt: resetAt)], fetchedAt: resetAt.addingTimeInterval(-5))
        let afterReset = ProviderSnapshot(provider: .chatgpt, status: .connected, sourceDescription: "",
            windows: [QuotaWindow(id: "primary", label: "", usedPercent: 0)])
        let chat = TestProvider([beforeReset, afterReset])
        let web = TestProvider([snapshot([], kind: .geminiWeb)])
        let coordinator = QuotaCoordinator(settings: settings, providers: [chat, web])
        coordinator.start()
        defer { coordinator.stop() }
        let deadline = Date.now.addingTimeInterval(3)
        while coordinator.recentResetEvents.isEmpty && Date.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await chat.calls == 2)
        #expect(await web.calls == 1)
        #expect(coordinator.recentResetEvents.count == 1)
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        await coordinator.refreshAll(force: true)
        #expect(await chat.calls == 2)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await Task.yield()
        await coordinator.refreshAll()
        #expect(await chat.calls == 3)
    }
}

@Test func cliNotificationsAreSafe() async {
    guard Bundle.main.bundleURL.pathExtension != "app" else { return }
    let notifications = NotificationManager()
    #expect(await !notifications.requestAuthorization())
    await notifications.sendTestNotification()
    await notifications.sendLowQuotaNotification(provider: .chatgpt, window: window(3))
    await notifications.sendResetNotification(for: ResetEvent(provider: .chatgpt, windowId: "primary", windowLabel: "",
                                                              previousRemainingPercent: 12, currentRemainingPercent: 100))
}

@MainActor @Test func quotaHistoryBurnRateAndHourlyBuckets() async {
    await withDefaults { defaults in
        let store = QuotaHistoryStore(defaults: defaults)
        let resetAt = instant.addingTimeInterval(3 * 3600) // 3h left in 5h window (2h elapsed)
        let firstWindow = QuotaWindow(id: "gemini-5h", label: "Gemini · 5 小时", usedPercent: 20, windowDurationSeconds: 18_000, resetAt: resetAt)
        let firstSnap = ProviderSnapshot(provider: .antigravity, status: .connected, sourceDescription: "agy", windows: [firstWindow], fetchedAt: instant)
        store.record(snapshot: firstSnap, now: instant)

        // Single-sample fallback: 20% used in 2h elapsed = 10%/h window average
        let avgMetrics = store.burnMetrics(for: .antigravity, window: firstWindow, now: instant)
        #expect(avgMetrics.isWindowAverage)
        #expect(abs((avgMetrics.burnRatePerHour ?? 0) - 10.0) < 0.01)
        #expect(abs((avgMetrics.projectedRemainingAtReset ?? 0) - 50.0) < 0.01)

        // Second sample 30 minutes later: used jumped from 20% to 25% -> live rate = 10%/h
        let later = instant.addingTimeInterval(1800)
        let secondWindow = QuotaWindow(id: "gemini-5h", label: "Gemini · 5 小时", usedPercent: 25, windowDurationSeconds: 18_000, resetAt: resetAt)
        let secondSnap = ProviderSnapshot(provider: .antigravity, status: .connected, sourceDescription: "agy", windows: [secondWindow], fetchedAt: later)
        store.record(snapshot: secondSnap, now: later)

        let liveMetrics = store.burnMetrics(for: .antigravity, window: secondWindow, now: later)
        #expect(!liveMetrics.isWindowAverage)
        #expect(abs((liveMetrics.burnRatePerHour ?? 0) - 10.0) < 0.01)
        #expect(liveMetrics.formattedBurnRate == "10%/h")

        let summary = store.usageSummary(for: .antigravity, now: later)
        #expect(summary.buckets.count == 24)
        #expect(abs(summary.totalBurn24h - 5.0) < 0.01)

        // Persistence round-trip
        let reloaded = QuotaHistoryStore(defaults: defaults)
        #expect(abs(reloaded.usageSummary(for: .antigravity, now: later).totalBurn24h - 5.0) < 0.01)
    }
}
