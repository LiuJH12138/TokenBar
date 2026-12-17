import AppKit
import Foundation
import Observation
import Testing
@testable import TokenBarCore

private let instant = Date(timeIntervalSince1970: 1_767_312_000) // 2026-01-02 00:00:00 UTC
private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}

private func at(_ seconds: TimeInterval) -> Date { instant.addingTimeInterval(seconds) }

private func window(_ remaining: Double, seconds: Double? = nil, duration: Double? = 36_000,
                    id: String = "primary", blocked: Bool = false, pool: String? = nil, label: String = "测试额度") -> QuotaWindow {
    QuotaWindow(id: id, label: label, usedPercent: 100 - remaining, windowDurationSeconds: duration,
                resetAt: seconds.map(instant.addingTimeInterval), isLimitReached: blocked, poolID: pool)
}

private func snapshot(_ windows: [QuotaWindow], kind: ProviderKind = .chatgpt,
                      status: ProviderAuthStatus = .connected, account: String? = nil,
                      time: Date = instant, estimated: Bool = false) -> ProviderSnapshot {
    ProviderSnapshot(provider: kind, accountLabel: account, status: status, sourceDescription: "fixture", windows: windows,
                     fetchedAt: time, isEstimated: estimated)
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
    #expect(window(50).formattedResetClock(now: instant, calendar: utc) == nil)
    #expect(window(90, seconds: 30).formattedResetClock(now: instant, calendar: utc)?.contains("今天") == true)
    #expect(window(90, seconds: 86_400).formattedResetClock(now: instant, calendar: utc)?.contains("今天") == false)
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

@MainActor @Test func persistentResetDeduplication() throws {
    let defaults = InMemoryKeyValueStore()
    let first = ResetDetector(defaults: defaults, now: instant)
    let low = snapshot([window(60, seconds: 3600)])
    let high = snapshot([window(100, seconds: 3600)])
    #expect(first.detect(in: low, now: instant).isEmpty)
    first.flush()
    let restored = ResetDetector(defaults: defaults, now: instant)
    let events = restored.detect(in: high, now: instant)
    #expect(events.count == 1)
    #expect(events.first?.previousRemainingPercent == 60)
    #expect(events.first?.currentRemainingPercent == 100)
    #expect(restored.detect(in: high, now: instant).isEmpty)
    restored.markDelivered(try #require(events.first), accountID: nil, at: instant)
    restored.flush()
    let relaunched = ResetDetector(defaults: defaults, now: instant)
    #expect(relaunched.detect(in: low, now: instant).isEmpty)
    #expect(relaunched.detect(in: high, now: instant).isEmpty)
    #expect(relaunched.detect(in: low, now: instant).isEmpty)
    #expect(relaunched.detect(in: snapshot([window(100, seconds: 7200)]), now: instant).count == 1)
}

@Test(arguments: [
    (94.0, 98.0, 60.0, 60.0, true),
    (94, 98, 600, 1201, true),
    (94, 98, 600, 1200, false),
    (95, 100, 0, 1800, false),
    (80, 97, 0, 1800, false),
    (100, 100, 0, 1800, false)
])
@MainActor func resetBoundaries(example: (Double, Double, Double, Double, Bool)) {
    let defaults = InMemoryKeyValueStore()
    let detector = ResetDetector(defaults: defaults, now: instant)
    _ = detector.detect(in: snapshot([window(example.0, seconds: example.2)]), now: instant)
    let result = detector.detect(in: snapshot([window(example.1, seconds: example.3)]), now: instant)
    #expect(result.count == (example.4 ? 1 : 0))
}

@MainActor @Test func accountSwitchDoesNotNotify() {
    let defaults = InMemoryKeyValueStore()
    let detector = ResetDetector(defaults: defaults, now: instant)
    _ = detector.detect(in: snapshot([window(30)], account: "a"), now: instant)
    #expect(detector.detect(in: snapshot([window(100)], account: "b"), now: instant).isEmpty)
}

@MainActor @Test func persistentSettings() {
    let defaults = InMemoryKeyValueStore()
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

@Test func cliNotificationsAreSafe() async {
    guard Bundle.main.bundleURL.pathExtension != "app" else { return }
    let notifications = NotificationManager()
    #expect(await !notifications.requestAuthorization())
    #expect(await notifications.sendTestNotification() == .unsupportedEnvironment)
    #expect(await notifications.sendLowQuotaNotification(provider: .chatgpt, window: window(3)) == .unsupportedEnvironment)
    let event = ResetEvent(provider: .chatgpt, windowId: "primary", windowLabel: "",
                           previousRemainingPercent: 12, currentRemainingPercent: 100, detectedAt: instant)
    #expect(await notifications.sendResetNotification(for: event) == .unsupportedEnvironment)
}

@MainActor @Test func quotaHistoryBurnRateAndHourlyBuckets() {
    let defaults = InMemoryKeyValueStore()
    let store = QuotaHistoryStore(defaults: defaults, now: instant)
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

    let summary = store.usageSummary(for: .antigravity, now: later, calendar: utc)
    #expect(summary.buckets.count == 24)
    #expect(abs(summary.totalBurn24h - 5.0) < 0.01)

    // Persistence round-trip
    store.flush()
    let reloaded = QuotaHistoryStore(defaults: defaults, now: later)
    #expect(abs(reloaded.usageSummary(for: .antigravity, now: later, calendar: utc).totalBurn24h - 5.0) < 0.01)
}

// MARK: - Settings and model safety

@MainActor @Test func inMemorySettingsAndEntryRecovery() {
    let memory = InMemoryKeyValueStore()
    memory.set(false, forKey: "showFloatingHUD")
    memory.set(false, forKey: "showMenuBarExtra")
    memory.set(Double.nan, forKey: "lowQuotaThresholdPercent")
    memory.set(Double.infinity, forKey: "hudVerticalRatio")
    let settings = AppSettings(defaults: memory)
    #expect(settings.showFloatingHUD && !settings.showMenuBarExtra)
    #expect(memory.bool(forKey: "showFloatingHUD"))
    #expect(settings.lowQuotaThresholdPercent == 10)
    #expect(settings.hudVerticalRatio == 0.38)
    settings.showFloatingHUD = false
    #expect(!settings.showFloatingHUD && settings.showMenuBarExtra)
    settings.showMenuBarExtra = false
    #expect(settings.showFloatingHUD && !settings.showMenuBarExtra)
    #expect(AppSettings(defaults: memory).showFloatingHUD)
    settings.hudVerticalRatio = 0.91
    #expect(memory.double(forKey: "hudVerticalRatio") == 0.91)
    memory.removeObject(forKey: "hudVerticalRatio")
    #expect(memory.object(forKey: "hudVerticalRatio") == nil)
    #expect(InMemoryKeyValueStore().object(forKey: "showFloatingHUD") == nil)
}

@MainActor @Test func loginStatusReadback() {
    let settings = AppSettings(defaults: InMemoryKeyValueStore())
    settings.applyLoginStatus(.requiresApproval)
    #expect(settings.launchAtLogin && settings.launchAtLoginRequiresApproval)
    #expect(settings.loginStatusMessage != nil)
    settings.applyLoginStatus(.enabled)
    #expect(settings.launchAtLogin && !settings.launchAtLoginRequiresApproval)
    #expect(settings.loginStatusMessage == nil)
    settings.applyLoginStatus(.notRegistered)
    #expect(!settings.launchAtLogin && !settings.launchAtLoginRequiresApproval)
    if Bundle.main.bundleURL.pathExtension != "app" {
        settings.refreshLaunchAtLoginStatus()
        #expect(!settings.launchAtLogin)
    }
}

@Test(arguments: [Double.nan, .infinity, -.infinity])
@MainActor func invalidUsageIsUnavailable(usage: Double) throws {
    let invalid = QuotaWindow(id: "primary", label: "Bad", usedPercent: usage)
    #expect(!invalid.hasValidUsage)
    #expect(invalid.effectiveRemainingPercent == nil)
    #expect(invalid.remainingPercent == 0)
    #expect(invalid.paceStatus(now: instant) == .unknown)
    let decoded = try JSONDecoder().decode(QuotaWindow.self, from: JSONEncoder().encode(invalid))
    #expect(!decoded.hasValidUsage)
    let reading = snapshot([invalid])
    #expect(reading.headlineRemainingPercent == nil)
    #expect(SmartRecommendationEngine.recommend(from: [reading], now: instant).recommendedProvider == nil)
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: instant)
    store.record(snapshot: reading, now: instant)
    #expect(store.usageSummary(for: .chatgpt, now: instant, calendar: utc).recentSampleCount == 0)
    #expect(store.burnMetrics(for: .chatgpt, window: invalid, now: instant) == WindowBurnMetrics())
}

@Test func explicitPoolsAndDeterministicRecommendations() throws {
    let blocked = window(88, id: "weekly-limit", blocked: true, pool: "a", label: "不同名称")
    #expect(blocked.isDepleted)
    #expect(blocked.effectiveRemainingPercent == 0)
    let members = [
        blocked, window(99, seconds: 10, id: "five", pool: "a", label: "组 · 短期"),
        window(60, seconds: 20_000, id: "x", pool: "b", label: "组 · 较晚"),
        window(60, seconds: 19_000, id: "x2", pool: "d", label: "同分较后池"),
        window(60, seconds: 19_000, id: "z", pool: "c", label: "同分较后窗口"),
        window(60, seconds: 19_000, id: "a", pool: "c", label: "确定胜出")
    ]
    let candidate = snapshot(members, kind: .antigravity, estimated: true)
    let rec = SmartRecommendationEngine.recommend(from: [candidate], now: instant)
    #expect(rec.reason.contains("确定胜出"))
    #expect(rec.reason.contains("估算"))
    let reversed = snapshot(members.reversed(), kind: .antigravity, estimated: true)
    #expect(rec == SmartRecommendationEngine.recommend(from: [reversed], now: instant))
    #expect(try JSONDecoder().decode(QuotaWindow.self, from: JSONEncoder().encode(blocked)).poolID == "a")
    let web = snapshot([window(60, seconds: 10_000)], kind: .geminiWeb)
    let chat = snapshot([window(60, seconds: 20_000)])
    #expect(SmartRecommendationEngine.recommend(from: [chat, web], now: instant).rankedProviders == [.geminiWeb, .chatgpt])
    let addon = snapshot([window(20), window(90, seconds: 60, id: "code_review")])
    #expect(SmartRecommendationEngine.recommend(from: [addon, web], now: instant).recommendedProvider == .geminiWeb)
}

@Test func safeMetricFormatting() {
    for invalid in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -1] {
        let metrics = WindowBurnMetrics(burnRatePerHour: invalid, projectedRemainingAtReset: invalid,
                                        estimatedHoursUntilExhausted: invalid)
        #expect(metrics.formattedBurnRate == nil)
        #expect(metrics.formattedProjection(window: window(50, seconds: 60), now: instant) == nil)
    }
    #expect(WindowBurnMetrics(estimatedHoursUntilExhausted: 0.25)
        .formattedProjection(window: window(20, seconds: 3600), now: instant) == "约 15m 后耗尽")
    #expect(WindowBurnMetrics(projectedRemainingAtReset: 35)
        .formattedProjection(window: window(20), now: instant) == "重置时预计剩 35%")
    #expect(WindowBurnMetrics().formattedProjection(window: window(20, blocked: true), now: instant) == "已耗尽")
}

@Test func resetMessageReflectsActualRecovery() {
    func text(_ remaining: Double) -> (title: String, body: String) {
        NotificationManager.resetContent(for: ResetEvent(provider: .geminiLocal, windowId: "flash", windowLabel: "Flash",
            previousRemainingPercent: 50, currentRemainingPercent: remaining, detectedAt: instant))
    }
    #expect(text(99.5).title.contains("已回满"))
    #expect(!text(99.4).title.contains("回满"))
    #expect(text(98).title.contains("98%"))
    #expect(text(98).body.contains("98%"))
}

// MARK: - Time series and persistence

@MainActor @Test func accountHistoryAndLegacyMigration() throws {
    let memory = InMemoryKeyValueStore()
    let legacy = [
        QuotaSample(timestamp: at(-7200), provider: .chatgpt, windowId: "primary", usedPercent: 1, remainingPercent: 99, resetAt: nil),
        QuotaSample(timestamp: at(-3600), provider: .chatgpt, windowId: "primary", usedPercent: 4, remainingPercent: 96, resetAt: nil)
    ]
    memory.set(try JSONEncoder().encode(legacy), forKey: "TokenBar.quotaHistory.v1")
    let store = QuotaHistoryStore(defaults: memory, now: instant)
    let alice = "alice@example.invalid"
    let bob = "bob@example.invalid"
    let a = snapshot([window(50)], account: alice, time: at(-1800))
    let b = snapshot([window(90)], account: bob, time: at(-1800))
    let aID = try #require(a.accountID)
    let bID = try #require(b.accountID)
    #expect(aID != bID && aID.count == 64)
    #expect(aID == snapshot([], account: " \(alice)\n").accountID)
    #expect(snapshot([], account: "  ").accountID == nil)
    store.record(snapshot: a, now: instant)
    store.record(snapshot: b, now: instant)
    #expect(store.usageSummary(for: .chatgpt, accountID: aID, now: instant, calendar: utc).totalBurn24h == 0)
    store.record(snapshot: snapshot([window(45)], account: alice), now: instant)
    store.record(snapshot: snapshot([window(75)], account: bob), now: instant)
    #expect(store.burnMetrics(for: .chatgpt, window: window(45), accountID: aID, now: instant).burnRatePerHour == 10)
    #expect(store.burnMetrics(for: .chatgpt, window: window(75), accountID: bID, now: instant).burnRatePerHour == 30)
    #expect(memory.data(forKey: "TokenBar.quotaHistory.v2") == nil)
    store.flush()
    let data = try #require(memory.data(forKey: "TokenBar.quotaHistory.v2"))
    #expect(!String(decoding: data, as: UTF8.self).contains("@example.invalid"))
    let loaded = QuotaHistoryStore(defaults: memory, now: instant)
    #expect(loaded.usageSummary(for: .chatgpt, now: instant, calendar: utc).totalBurn24h == 3)
    #expect(loaded.usageSummary(for: .chatgpt, accountID: aID, now: instant, calendar: utc).totalBurn24h == 5)
    #expect(loaded.usageSummary(for: .chatgpt, accountID: bID, now: instant, calendar: utc).totalBurn24h == 15)
}

@MainActor @Test func historyRejectsInvalidSamplesAndSurvivesCorruption() throws {
    let memory = InMemoryKeyValueStore()
    let key = "TokenBar.quotaHistory.v2"
    let rows: [[String: Any]] = [
        ["provider": "chatgpt", "timestamp": at(-600).timeIntervalSinceReferenceDate, "usedPercent": 10, "remainingPercent": 90, "windowId": "primary"],
        ["provider": "unknown", "timestamp": instant.timeIntervalSinceReferenceDate, "usedPercent": 20, "remainingPercent": 80, "windowId": "primary"],
        ["provider": "chatgpt", "timestamp": "broken"],
        ["provider": "chatgpt", "timestamp": Double.greatestFiniteMagnitude, "usedPercent": 80, "remainingPercent": 20, "windowId": "primary"],
        ["provider": "chatgpt", "timestamp": instant.timeIntervalSinceReferenceDate, "usedPercent": 15, "remainingPercent": 85, "windowId": "primary"]
    ]
    memory.set(try JSONSerialization.data(withJSONObject: rows), forKey: key)
    let store = QuotaHistoryStore(defaults: memory, now: instant)
    for seconds in [Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude, -.greatestFiniteMagnitude, 1, -49 * 3600] {
        store.record(snapshot: snapshot([window(1)], time: at(seconds)), now: instant)
    }
    store.record(snapshot: snapshot([window(1)], status: .degraded), now: instant)
    store.record(snapshot: snapshot([window(1)], estimated: true), now: instant)
    store.record(snapshot: snapshot([window(1)], time: at(-100)), now: instant)
    let summary = store.usageSummary(for: .chatgpt, now: instant, calendar: utc)
    #expect(summary.recentSampleCount == 2)
    #expect(summary.totalBurn24h == 5)
    #expect(store.burnMetrics(for: .chatgpt, window: window(85), now: instant).burnRatePerHour == 30)
    #expect(store.usageSummary(for: .chatgpt, now: at(-1), calendar: utc).recentSampleCount == 1)
    for invalid in [Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude, -.greatestFiniteMagnitude] {
        let invalidSummary = store.usageSummary(for: .chatgpt, now: at(invalid), calendar: utc)
        #expect(invalidSummary.recentSampleCount == 0)
        #expect(invalidSummary.totalBurn24h == 0)
        #expect(invalidSummary.buckets.count == 24)
    }
    store.record(snapshot: snapshot([window(87)], time: at(-100)), now: at(-100))
    store.flush()
    let data = try #require(memory.data(forKey: key))
    let cleaned = try JSONDecoder().decode([QuotaSample].self, from: data)
    #expect(cleaned.map(\.timestamp) == [at(-600), at(-100)])
    #expect(store.usageSummary(for: .chatgpt, now: instant, calendar: utc).totalBurn24h == 3)
}

@MainActor @Test func usageSelectsOneCadencePerPool() {
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: instant)
    for step in [0.0, 1.0] {
        let time = at((step - 1) * 600)
        store.record(snapshot: snapshot([
            window(90 - 3 * step, duration: nil, id: "five-hour"),
            window(90 - 7 * step, duration: nil, id: "weekly")
        ], kind: .geminiWeb, time: time), now: instant)
        store.record(snapshot: snapshot([
            window(90 - 4 * step, duration: 604_800, id: "custom-A", pool: "one"),
            window(90 - 2 * step, duration: 18_000, id: "custom-B", pool: "one"),
            window(90 - 1 * step, duration: 86_400, id: "daily", pool: "two"),
            window(90 - 2 * step, duration: 604_800, id: "weekly", pool: "two")
        ], kind: .antigravity, time: time), now: instant)
        store.record(snapshot: snapshot([
            window(95 - 2 * step, id: "pro"), window(90 - 8 * step, id: "flash")
        ], kind: .geminiLocal, time: time), now: instant)
    }
    #expect(store.usageSummary(for: .geminiWeb, now: instant, calendar: utc).totalBurn24h == 3)
    #expect(store.usageSummary(for: .geminiWeb, preferredWindowIds: ["weekly", "weekly"], now: instant, calendar: utc).totalBurn24h == 7)
    #expect(store.usageSummary(for: .antigravity, now: instant, calendar: utc).totalBurn24h == 3)
    #expect(store.usageSummary(for: .geminiLocal, now: instant, calendar: utc).totalBurn24h == 10)
}

@MainActor @Test(arguments: [5.0, 10.0]) func rapidResetClearsOldRateAndCountsFirstUsage(gap: Double) {
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: instant)
    store.record(snapshot: snapshot([window(50, seconds: 0)], time: at(-1800)), now: instant)
    store.record(snapshot: snapshot([window(10, seconds: 0)]), now: instant)
    #expect(store.burnMetrics(for: .chatgpt, window: window(10), now: instant).burnRatePerHour == 80)
    let reset = window(97, seconds: 18_000, duration: 18_000)
    store.record(snapshot: snapshot([reset], time: at(gap)), now: at(gap))
    #expect(store.burnMetrics(for: .chatgpt, window: reset, now: at(gap)).burnRatePerHour == nil)
    let summary = store.usageSummary(for: .chatgpt, now: at(gap), calendar: utc)
    #expect(summary.totalBurn24h == 43)
    #expect(summary.buckets.last?.burnPercent == 3)
    let next = window(95, seconds: 18_000, duration: 18_000)
    store.record(snapshot: snapshot([next], time: at(605)), now: at(605))
    let rate = store.burnMetrics(for: .chatgpt, window: next, now: at(605)).burnRatePerHour
    #expect(abs((rate ?? 0) - 5 * 3600 / 605.0) < 0.001)
}

@MainActor @Test func resetShiftAndCorrectionHaveDifferentBaselines() {
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: instant)
    store.record(snapshot: snapshot([window(90, seconds: -600)], time: at(-1200)), now: instant)
    store.record(snapshot: snapshot([window(70, seconds: 17_400, duration: 18_000)]), now: instant)
    #expect(store.usageSummary(for: .chatgpt, now: instant, calendar: utc).totalBurn24h == 30)
    let rate = store.burnMetrics(for: .chatgpt, window: window(70), now: instant)
    #expect(rate.burnRatePerHour == 180)
    let correction = window(76, seconds: 17_400, duration: nil)
    store.record(snapshot: snapshot([correction], time: at(5)), now: at(5))
    #expect(store.burnMetrics(for: .chatgpt, window: correction, now: at(5)).burnRatePerHour == nil)
    #expect(store.usageSummary(for: .chatgpt, now: at(5), calendar: utc).totalBurn24h == 30)
}

@MainActor @Test func recoveryWithoutResetDateCountsFirstSpend() {
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: instant)
    store.record(snapshot: snapshot([window(15)], time: at(-5)), now: instant)
    store.record(snapshot: snapshot([window(98)]), now: instant)
    #expect(store.usageSummary(for: .chatgpt, now: instant, calendar: utc).totalBurn24h == 2)
    #expect(store.burnMetrics(for: .chatgpt, window: window(98), now: instant).burnRatePerHour == nil)
}

@MainActor @Test func recentBurnClipsIntervalsAtThreeHours() throws {
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: instant)
    for (offset, remaining) in [(-5.0, 100.0), (-4, 90), (-2, 50), (0, 40)] {
        store.record(snapshot: snapshot([window(remaining)], time: at(offset * 3600)), now: instant)
    }
    // Only one of the two hours in the 40-point interval is inside the three-hour lookback.
    let rate = try #require(store.burnMetrics(for: .chatgpt, window: window(40), now: instant).burnRatePerHour)
    #expect(abs(rate - 10) < 0.001)
}

@MainActor @Test func idleThreeHoursDoNotInheritWindowAverage() {
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: instant)
    let quota = window(50, seconds: 3600, duration: 18_000)
    store.record(snapshot: snapshot([window(90, seconds: 3600, duration: 18_000)], time: at(-4 * 3600)), now: instant)
    store.record(snapshot: snapshot([quota], time: at(-3 * 3600)), now: instant)
    store.record(snapshot: snapshot([quota]), now: instant)
    let metrics = store.burnMetrics(for: .chatgpt, window: quota, now: instant)
    #expect(metrics.burnRatePerHour == 0)
    #expect(!metrics.isWindowAverage)
    #expect(metrics.projectedRemainingAtReset == 50)
}

@MainActor @Test func mainChatQuotaTakesPrecedenceOverAddons() {
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: instant)
    for step in [0.0, 1.0] {
        let reading = snapshot([
            window(90 - 3 * step, duration: 604_800, id: "primary"),
            window(80 - 9 * step, duration: 18_000, id: "code_review")
        ], time: at(600 * (step - 1)))
        store.record(snapshot: reading, now: instant)
    }
    #expect(store.usageSummary(for: .chatgpt, now: instant, calendar: utc).totalBurn24h == 3)
    #expect(store.usageSummary(for: .chatgpt, preferredWindowIds: ["code_review"], now: instant, calendar: utc).totalBurn24h == 9)
}

@MainActor @Test(arguments: [
    ("2026-01-02T00:00:00Z", "GMT", [23, 0, 1]),
    ("2026-03-08T10:00:00Z", "America/Los_Angeles", [1, 3, 4]),
    ("2026-11-01T09:00:00Z", "America/Los_Angeles", [1, 1, 2])
])
func hourlyAllocationAcrossMidnightAndDST(example: (String, String, [Int])) throws {
    let transition = try Date(example.0, strategy: .iso8601)
    var calendar = utc
    calendar.timeZone = try #require(TimeZone(identifier: example.1))
    let end = transition.addingTimeInterval(5400)
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: end)
    store.record(snapshot: snapshot([window(85)], time: transition.addingTimeInterval(-1800)), now: end)
    store.record(snapshot: snapshot([window(45)], time: end), now: end)
    let summary = store.usageSummary(for: .chatgpt, now: end, calendar: calendar)
    #expect(summary.buckets.count == 24)
    let buckets = summary.buckets.suffix(3)
    #expect(buckets.map(\.burnPercent) == [10, 20, 10])
    #expect(buckets.map { calendar.component(.hour, from: $0.hourStart) } == example.2)
    #expect(summary.totalBurn24h == 40)
    #expect(summary.peakHourlyBurn == 20)
    #expect(summary.recentSampleCount == 2)
}

@MainActor @Test func hourlyAllocationAtExactBoundaryAndCutoff() {
    let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: instant)
    for (hour, remaining) in [(-25.0, 100.0), (-21, 80), (-1, 80), (0, 75)] {
        store.record(snapshot: snapshot([window(remaining)], time: at(hour * 3600)), now: instant)
    }
    let summary = store.usageSummary(for: .chatgpt, now: at(60), calendar: utc)
    #expect(summary.buckets.prefix(2).map(\.burnPercent) == [5, 5])
    #expect(summary.buckets.suffix(2).map(\.burnPercent) == [5, 0])
    // 24 aligned bars plus the part of yesterday's first hour that is still in the rolling total.
    #expect(abs(summary.totalBurn24h - (20 - 5.0 / 60)) < 0.001)
    #expect(summary.recentSampleCount == 3)
}

@MainActor @Test func capacityCoversFourWindowsAtTwoMinuteIntervals() throws {
    let memory = InMemoryKeyValueStore()
    let store = QuotaHistoryStore(defaults: memory, now: instant)
    let ids = ["a", "b", "c", "d"]
    for step in 0...780 {
        let time = at(Double(step - 780) * 120)
        let windows = ids.map { window(100 - Double(step) / 10, id: $0, pool: $0) }
        store.record(snapshot: snapshot(windows, kind: .antigravity, time: time), now: time)
    }
    store.flush()
    let data = try #require(memory.data(forKey: "TokenBar.quotaHistory.v2"))
    let samples = try JSONDecoder().decode([QuotaSample].self, from: data)
    for id in ids {
        let pool = samples.filter { $0.windowId == id }
        #expect(pool.count == 781)
        #expect(pool.first?.timestamp == at(-26 * 3600))
        #expect(pool.last?.timestamp == instant)
    }
    let loaded = QuotaHistoryStore(defaults: memory, now: instant)
    let summary = loaded.usageSummary(for: .antigravity, now: instant, calendar: utc)
    #expect(summary.buckets.count == 24)
    #expect(summary.buckets.allSatisfy { $0.sampleCount > 0 })
    #expect(abs(summary.peakHourlyBurn - 12) < 0.001)
    #expect(abs(summary.totalBurn24h - 24 * 12) < 0.001)
    #expect(summary.recentSampleCount == 721 * ids.count)
}

@MainActor @Test func resetAccountIsolationAndCooldownAcrossLaunches() throws {
    let memory = InMemoryKeyValueStore()
    let first = ResetDetector(defaults: memory, now: instant)
    let lowA = snapshot([window(40), window(30, id: "other")], account: "a")
    let lowB = snapshot([window(60)], account: "b")
    let highA = snapshot([window(100)], account: "a")
    let highB = snapshot([window(100)], account: "b")
    _ = first.detect(in: lowA, now: instant)
    _ = first.detect(in: lowB, now: instant)
    let event = try #require(first.detect(in: highA, now: instant).first)
    #expect(event.previousRemainingPercent == 40)
    first.markDelivered(event, accountID: highA.accountID, at: instant)
    first.flush()
    let second = ResetDetector(defaults: memory, now: instant)
    #expect(second.detect(in: highB, now: instant).first?.previousRemainingPercent == 60)
    #expect(second.detect(in: snapshot([window(100, id: "other")], account: "a"), now: instant).count == 1)
    _ = second.detect(in: lowA, now: instant)
    #expect(second.detect(in: highA, now: at(3599)).isEmpty)
    _ = second.detect(in: snapshot([window(40)], account: "a", time: at(3599)), now: at(3599))
    #expect(second.detect(in: snapshot([window(100)], account: "a", time: at(3600)), now: at(3600)).count == 1)
}

@MainActor @Test func resetUsesFetchTimeAndIgnoresStaleOrEstimatedReadings() {
    let detector = ResetDetector(defaults: InMemoryKeyValueStore(), now: instant)
    _ = detector.detect(in: snapshot([window(94, seconds: 600)]), now: instant)
    #expect(detector.detect(in: snapshot([window(98, seconds: 600)], time: at(30)), now: at(900)).isEmpty)
    #expect(detector.detect(in: snapshot([window(10)], time: at(5)), now: at(900)).isEmpty)
    _ = detector.detect(in: snapshot([window(10)], time: at(90), estimated: true), now: at(900))
    _ = detector.detect(in: snapshot([window(10)], status: .error, time: at(90)), now: at(900))
    #expect(detector.detect(in: snapshot([window(100)], time: at(100)), now: at(900)).isEmpty)
}

@MainActor @Test func resetMigrationAndLossyDecode() throws {
    let memory = InMemoryKeyValueStore()
    let old: [String: Any] = [
        "chatgpt.primary": ["account": "dev@example.invalid", "remaining": 10, "fetchedAt": instant.timeIntervalSinceReferenceDate],
        "chatgpt.expired": ["remaining": 5, "fetchedAt": at(-31 * 86_400).timeIntervalSinceReferenceDate],
        "chatgpt.damaged": ["remaining": "???"],
        "unknown.window": ["remaining": 12, "fetchedAt": instant.timeIntervalSinceReferenceDate]
    ]
    memory.set(try JSONSerialization.data(withJSONObject: old), forKey: "TokenBar.resetReadings.v1")
    let detector = ResetDetector(defaults: memory, now: instant)
    let high = snapshot([window(100)], account: "dev@example.invalid")
    #expect(detector.detect(in: high, now: instant).count == 1)
    #expect(memory.data(forKey: "TokenBar.resetReadings.v2") == nil)
    detector.flush()
    #expect(memory.data(forKey: "TokenBar.resetReadings.v1") == nil)
    let key = "TokenBar.resetReadings.v2"
    let data = try #require(memory.data(forKey: key))
    #expect(!String(decoding: data, as: UTF8.self).contains("dev@example.invalid"))
    var records = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    #expect(records.count == 1)
    records.append(["fetchedAt": false])
    records.append(["key": ["provider": "future", "windowId": "id"], "remaining": 73, "fetchedAt": instant.timeIntervalSinceReferenceDate])
    memory.set(try JSONSerialization.data(withJSONObject: records), forKey: key)
    let restored = ResetDetector(defaults: memory, now: instant)
    #expect(restored.pendingNotifications(in: high).count == 1)
    restored.flush()
    let cleaned = try #require(memory.data(forKey: key))
    #expect((try JSONSerialization.jsonObject(with: cleaned) as? [Any])?.count == 1)
    let expired = ResetDetector(defaults: memory, now: at(31 * 86_400))
    #expect(expired.pendingNotifications(in: high).isEmpty)
}

@MainActor @Test func burstWritesCoalesceAndFlushOnce() {
    let writer = CoalescedWrite()
    var saved: [Int] = []
    for value in 1...5 { writer.schedule { saved.append(value) } }
    #expect(saved.isEmpty)
    writer.flush()
    writer.flush()
    #expect(saved == [5])
}

// MARK: - Deterministic scheduling and notification fixtures

/// Re-evaluate only when an observed value changes. The suite timeout is a failure guard,
/// never the way a successful test advances time or observes a completed fetch.
@MainActor private func waitFor(_ condition: () -> Bool) async throws {
    while true {
        try Task.checkCancellation()
        let (changes, continuation) = AsyncStream<Void>.makeStream()
        if withObservationTracking(condition, onChange: { continuation.finish() }) { return }
        for await _ in changes {}
    }
}

@MainActor @Observable private final class ManualTime {
    var date = instant
    var tick = ContinuousClock.now
    private var sleepers: [UUID: (deadline: ContinuousClock.Instant, continuation: CheckedContinuation<Void, Error>)] = [:]

    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                sleepers[id] = (tick.advanced(by: duration), continuation)
            }
        } onCancel: {
            Task { @MainActor in
                self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
            }
        }
    }

    func advance(_ seconds: Int, wallSeconds: Int? = nil) {
        date = date.addingTimeInterval(Double(wallSeconds ?? seconds))
        tick = tick.advanced(by: .seconds(seconds))
        for (id, sleeper) in sleepers where sleeper.deadline <= tick {
            sleepers.removeValue(forKey: id)?.continuation.resume()
        }
    }

    func hasTimer(in seconds: Int) -> Bool {
        sleepers.values.contains { $0.deadline == tick.advanced(by: .seconds(seconds)) }
    }

    var timerCount: Int { sleepers.count }
}

@MainActor @Observable private final class TestProvider: QuotaProvider {
    nonisolated let kind: ProviderKind
    private let response: (Int) -> ProviderSnapshot
    private(set) var calls = 0
    var blockNext = false
    private var blocked: CheckedContinuation<Void, Never>?

    init(_ kind: ProviderKind, response: @escaping (Int) -> ProviderSnapshot) {
        self.kind = kind
        self.response = response
    }

    convenience init(_ first: ProviderSnapshot, _ rest: ProviderSnapshot...) {
        let values = [first] + rest
        self.init(first.provider) { call in values.dropFirst(call - 1).first ?? rest.last ?? first }
    }

    func fetchSnapshot() async -> ProviderSnapshot {
        calls += 1
        let value = response(calls)
        if blockNext {
            blockNext = false
            await withCheckedContinuation { blocked = $0 }
        }
        return value
    }

    func release() {
        blocked?.resume()
        blocked = nil
    }
}

@MainActor private final class TestNotifications: NotificationClient {
    var authorizations = 0
    var resetEvents: [ResetEvent] = []
    var lowProviders: [ProviderKind] = []
    var resetResults: [NotificationDeliveryResult] = []
    var lowResults: [NotificationDeliveryResult] = []
    var testResult: NotificationDeliveryResult = .delivered

    func requestAuthorization() async -> Bool {
        authorizations += 1
        return true
    }

    func sendResetNotification(for event: ResetEvent) async -> NotificationDeliveryResult {
        resetEvents.append(event)
        return resetResults.isEmpty ? .delivered : resetResults.removeFirst()
    }

    func sendLowQuotaNotification(provider: ProviderKind, window: QuotaWindow) async -> NotificationDeliveryResult {
        lowProviders.append(provider)
        return lowResults.isEmpty ? .delivered : lowResults.removeFirst()
    }

    func sendTestNotification() async -> NotificationDeliveryResult { testResult }
}

@MainActor private struct Fixture {
    let memory = InMemoryKeyValueStore()
    let settings: AppSettings
    let center = NotificationCenter()
    let time = ManualTime()
    let notifications = TestNotifications()

    init(_ enabled: Set<ProviderKind> = [.chatgpt], alerts: Bool = false) {
        settings = AppSettings(defaults: memory)
        settings.enabledProviders = enabled
        settings.notifyOnReset = alerts
        settings.notifyOnLowQuota = alerts
        settings.refreshIntervalMinutes = 2
    }

    func coordinator(_ providers: any QuotaProvider...) -> QuotaCoordinator {
        QuotaCoordinator(settings: settings, providers: providers, notifications: notifications,
                         now: { time.date }, monotonicNow: { time.tick },
                         sleep: { try await time.sleep(for: $0) }, notificationCenter: center)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct CoordinatorTests {
    @Test func coordinatorRefreshesAndDebounces() async {
        let fixture = Fixture()
        let chat = TestProvider(.chatgpt) { call in
            snapshot([window(call == 1 ? 50 : 100)], time: fixture.time.date)
        }
        let web = TestProvider(snapshot([window(25)], kind: .geminiWeb))
        let coordinator = fixture.coordinator(web, chat)
        defer { coordinator.stop() }
        await coordinator.refreshAll()
        fixture.time.advance(29, wallSeconds: 3600)
        await coordinator.popoverDidOpen()
        #expect(chat.calls == 1)
        #expect(web.calls == 0)
        #expect(coordinator.orderedSnapshots.map(\.provider) == [.chatgpt])
        #expect(coordinator.recommendation.recommendedProvider == .chatgpt)
        #expect(coordinator.lastUpdatedAt == instant)
        fixture.time.advance(1, wallSeconds: -3600)
        await coordinator.popoverDidOpen()
        #expect(chat.calls == 2)
        #expect(coordinator.recentResetEvents.count == 1)
        await coordinator.refresh(provider: .chatgpt)
        #expect(chat.calls == 3)
        #expect(!coordinator.isRefreshing)
    }

    @Test func staleSnapshotsHaveNoSideEffectsAndRollbackRecovers() async {
        let fixture = Fixture(alerts: true)
        let original = snapshot([window(45)], account: "a")
        let switched = snapshot([window(90)], account: "b", time: at(-120))
        let recovered = snapshot([window(78)], account: "b", time: at(-300))
        let chat = TestProvider(original,
                                snapshot([window(100)], account: "a", time: at(-1)),
                                snapshot([window(5)], account: "a", time: at(-2)),
                                switched, recovered, snapshot([window(1)], account: "b", time: at(.infinity)))
        let coordinator = fixture.coordinator(chat)
        defer { coordinator.stop() }
        await coordinator.refreshAll()
        fixture.time.advance(25)
        await coordinator.refreshAll(force: true)
        await coordinator.refreshAll(force: true)
        #expect(coordinator.snapshots[.chatgpt] == original)
        #expect(coordinator.historyVersion == 1)
        #expect(coordinator.lastUpdatedAt == instant)
        #expect(coordinator.recentResetEvents.isEmpty)
        #expect(fixture.notifications.lowProviders.isEmpty && fixture.notifications.resetEvents.isEmpty)
        fixture.time.advance(5)
        await coordinator.popoverDidOpen()
        #expect(coordinator.snapshots[.chatgpt] == switched)
        fixture.time.date = at(-300)
        await coordinator.refreshAll(force: true)
        await coordinator.refreshAll(force: true)
        #expect(coordinator.snapshots[.chatgpt] == recovered)
        #expect(coordinator.historyVersion == 3)
        #expect(coordinator.usageSummary(for: .chatgpt).recentSampleCount == 1)
    }

    @Test func coordinatorUsesCurrentAccountForAllMetrics() async {
        let fixture = Fixture()
        let chat = TestProvider(snapshot([window(60)], account: "a", time: at(-1800)),
                                snapshot([window(80)], account: "b", time: at(-1800)),
                                snapshot([window(55)], account: "a"), snapshot([window(65)], account: "b"))
        let coordinator = fixture.coordinator(chat)
        defer { coordinator.stop() }
        for _ in 0..<3 { await coordinator.refreshAll(force: true) }
        #expect(coordinator.usageSummary(for: .chatgpt).totalBurn24h == 5)
        #expect(coordinator.burnMetrics(for: .chatgpt, window: window(55)).burnRatePerHour == 10)
        await coordinator.refreshAll(force: true)
        #expect(coordinator.usageSummary(for: .chatgpt).totalBurn24h == 15)
        #expect(coordinator.burnMetrics(for: .chatgpt, window: window(65)).burnRatePerHour == 30)
    }

    @Test func targetedResetAndWorkspaceWake() async throws {
        let fixture = Fixture([.chatgpt, .geminiWeb])
        let time = fixture.time
        let chat = TestProvider(.chatgpt) { call in
            snapshot([call == 1 ? window(55, seconds: 20) : window(100)], time: time.date)
        }
        let web = TestProvider(snapshot([], kind: .geminiWeb))
        let coordinator = fixture.coordinator(chat, web)
        coordinator.start()
        defer { coordinator.stop() }
        try await waitFor { time.hasTimer(in: 30) && !coordinator.isRefreshing && web.calls == 1 }
        time.advance(30, wallSeconds: 20)
        try await waitFor { time.hasTimer(in: 10) }
        #expect(chat.calls == 1)
        time.advance(10)
        try await waitFor { chat.calls == 2 && !coordinator.isRefreshing }
        #expect(web.calls == 1)
        #expect(coordinator.recentResetEvents.count == 1)
        fixture.center.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitFor { time.timerCount == 0 }
        time.advance(600)
        await coordinator.refreshAll(force: true)
        #expect(chat.calls == 2)
        fixture.center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitFor { chat.calls == 3 && web.calls == 2 && !coordinator.isRefreshing }
        #expect(time.hasTimer(in: 120))
    }

    @Test func stopCancelsQueuedStartsWakesAndInFlightResults() async throws {
        let fixture = Fixture(alerts: true)
        let chat = TestProvider(snapshot([window(20)]), snapshot([window(80)]))
        let coordinator = fixture.coordinator(chat)
        coordinator.start()
        coordinator.stop()
        coordinator.start()
        fixture.center.post(name: NSWorkspace.willSleepNotification, object: nil)
        fixture.center.post(name: NSWorkspace.didWakeNotification, object: nil)
        coordinator.stop()
        chat.blockNext = true
        let manual = Task { await coordinator.refreshAll(force: true) }
        try await waitFor { chat.calls == 1 }
        coordinator.stop()
        coordinator.start()
        defer { coordinator.stop() }
        try await waitFor { chat.calls == 2 && !coordinator.isRefreshing }
        chat.release()
        await manual.value
        #expect(chat.calls == 2)
        #expect(fixture.notifications.authorizations == 1)
        #expect(coordinator.snapshots[.chatgpt]?.headlineRemainingPercent == 80)
        #expect(coordinator.historyVersion == 1)
        coordinator.stop()
        try await waitFor { fixture.time.timerCount == 0 }
        fixture.center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await coordinator.refreshAll(force: true)
        #expect(chat.calls == 3)
    }

    @Test func slowProviderDoesNotBlockPeriodicPolling() async throws {
        let fixture = Fixture([.chatgpt, .geminiWeb])
        let time = fixture.time
        let slow = TestProvider(snapshot([window(55)]))
        slow.blockNext = true
        let fast = TestProvider(.geminiWeb) { _ in snapshot([window(50)], kind: .geminiWeb, time: time.date) }
        let coordinator = fixture.coordinator(slow, fast)
        coordinator.start()
        defer { slow.release(); coordinator.stop() }
        try await waitFor { slow.calls == 1 && coordinator.historyVersion == 1 && time.hasTimer(in: 120) }
        for round in 2...4 {
            time.advance(120)
            try await waitFor { coordinator.historyVersion == round && time.hasTimer(in: 120) }
            #expect(slow.calls == 1)
            #expect(fast.calls == round)
            #expect(coordinator.isRefreshing)
        }
        slow.release()
        try await waitFor { !coordinator.isRefreshing }
        #expect(coordinator.historyVersion == 5)
        fixture.settings.refreshIntervalMinutes = 5
        try await waitFor { time.hasTimer(in: 300) && time.timerCount == 1 }
    }
}

extension CoordinatorTests {
    @Test func simultaneousPathChangesAndDisableClearOldState() async throws {
        let fixture = Fixture([.geminiLocal, .antigravity], alerts: true)
        func provider(_ kind: ProviderKind) -> TestProvider {
            TestProvider(kind) { call in
                snapshot([window(5, seconds: call == 1 ? 10 : nil)], kind: kind, time: fixture.time.date)
            }
        }
        let local = provider(.geminiLocal)
        let agy = provider(.antigravity)
        let coordinator = fixture.coordinator(local, agy)
        coordinator.start()
        defer { coordinator.stop() }
        try await waitFor { coordinator.historyVersion == 2 && !coordinator.isRefreshing && fixture.time.hasTimer(in: 20) }
        #expect(fixture.notifications.lowProviders.count == 2)
        fixture.settings.customGeminiCredsPath = "/fixture/gemini-v2"
        fixture.settings.customAntigravityCLIPath = "/fixture/agy-v2"
        try await waitFor { local.calls == 2 && agy.calls == 2 && !coordinator.isRefreshing && fixture.time.timerCount == 1 }
        #expect(coordinator.historyVersion >= 4)
        #expect(fixture.notifications.lowProviders.count == 4)
        #expect(!fixture.time.hasTimer(in: 20))
        fixture.settings.enabledProviders.remove(.geminiLocal)
        try await waitFor { coordinator.snapshots[.geminiLocal] == nil }
        fixture.settings.enabledProviders.insert(.geminiLocal)
        try await waitFor { local.calls == 3 && !coordinator.isRefreshing }
        #expect(fixture.notifications.lowProviders.count == 5)
        #expect(fixture.notifications.lowProviders.last == .geminiLocal)
        #expect(agy.calls == 2)
    }

    @Test func oldPathResultIsDiscardedBeforeSettingsObservation() async throws {
        let fixture = Fixture([.geminiLocal], alerts: true)
        let provider = TestProvider(snapshot([window(1, seconds: 5)], kind: .geminiLocal),
                                    snapshot([window(60)], kind: .geminiLocal))
        provider.blockNext = true
        let coordinator = fixture.coordinator(provider)
        defer { provider.release(); coordinator.stop() }
        let old = Task { await coordinator.refreshAll() }
        try await waitFor { provider.calls == 1 }
        // A manual refresh before start() has no settings observer to cancel its in-flight task.
        fixture.settings.customGeminiCredsPath = "/fixture/replacement"
        provider.release()
        await old.value
        #expect(coordinator.snapshots.isEmpty)
        #expect(coordinator.historyVersion == 0)
        #expect(fixture.notifications.lowProviders.isEmpty)
        await coordinator.refreshAll()
        #expect(coordinator.snapshots[.geminiLocal]?.headlineRemainingPercent == 60)
        #expect(provider.calls == 2)
    }

    @Test(arguments: [true, false])
    func resetRefreshRetriesAreBounded(eventualSuccess: Bool) async throws {
        let fixture = Fixture()
        let time = fixture.time
        let chat = TestProvider(.chatgpt) { call in
            if call == 1 { return snapshot([window(55, seconds: 10)], account: "account") }
            if eventualSuccess && call == 4 {
                return snapshot([window(100, seconds: 10)], account: "account", time: time.date)
            }
            return snapshot([], status: .error, time: time.date)
        }
        let coordinator = fixture.coordinator(chat)
        coordinator.start()
        defer { coordinator.stop() }
        try await waitFor { time.hasTimer(in: 20) && time.hasTimer(in: 120) }
        time.advance(20)
        try await waitFor { chat.calls == 2 && time.hasTimer(in: 5) }
        time.advance(5)
        try await waitFor { chat.calls == 3 && time.hasTimer(in: 15) }
        time.advance(15)
        try await waitFor { chat.calls == 4 && !coordinator.isRefreshing && time.timerCount == 1 }
        #expect(coordinator.recentResetEvents.count == (eventualSuccess ? 1 : 0))
        #expect(time.hasTimer(in: 80))
        #expect(coordinator.snapshots[.chatgpt]?.status == (eventualSuccess ? .connected : .error))
    }

    @Test func inFlightBeforeResetDoesNotConsumeTheRefresh() async throws {
        let fixture = Fixture()
        let time = fixture.time
        let chat = TestProvider(.chatgpt) { call in
            snapshot([call < 3 ? window(50, seconds: 10) : window(100)], time: time.date)
        }
        let coordinator = fixture.coordinator(chat)
        coordinator.start()
        defer { chat.release(); coordinator.stop() }
        try await waitFor { time.hasTimer(in: 20) }
        time.advance(1)
        chat.blockNext = true
        let preReset = Task { await coordinator.refresh(provider: .chatgpt) }
        try await waitFor { chat.calls == 2 }
        time.advance(19)
        #expect(coordinator.isRefreshing)
        chat.release()
        await preReset.value
        try await waitFor { chat.calls == 3 && !coordinator.isRefreshing }
        #expect(coordinator.recentResetEvents.count == 1)
        #expect(time.timerCount == 1)
    }

    @Test func notificationFailureRecoveryAndHysteresis() async {
        let fixture = Fixture(alerts: true)
        let notifications = fixture.notifications
        notifications.lowResults = [.unauthorized, .failed("offline"), .delivered]
        let readings: [Double] = [10, 9, 8, 11, 10, 14, 8, 15, 9]
        let provider = TestProvider(.chatgpt) { call in
            guard let remaining = readings.dropFirst(call - 1).first else {
                Issue.record("发生了额外的额度请求")
                return snapshot([], status: .error)
            }
            return snapshot([window(remaining)])
        }
        let coordinator = fixture.coordinator(provider)
        defer { coordinator.stop() }
        for count in [1, 2, 3, 3, 3, 3, 3, 3, 4] {
            await coordinator.refreshAll(force: true)
            #expect(notifications.lowProviders.count == count)
        }
        for result: NotificationDeliveryResult in [.delivered, .failed("offline"), .unauthorized, .unsupportedEnvironment] {
            notifications.testResult = result
            #expect(await coordinator.sendTestNotification() == result)
        }
    }

    @Test func resetDeliveryRetriesAcrossRelaunchWithoutDuplicateEvents() async throws {
        let fixture = Fixture(alerts: true)
        let notifications = fixture.notifications
        notifications.resetResults = [.unauthorized, .failed("offline"), .delivered]
        let low = snapshot([window(50, seconds: 3600)], account: "a")
        let high = snapshot([window(100, seconds: 3600)], account: "a")
        let first = fixture.coordinator(TestProvider(low, high))
        await first.refreshAll()
        await first.refreshAll(force: true)
        let event = try #require(first.recentResetEvents.first)
        #expect(notifications.resetEvents == [event])
        first.stop()
        let next = fixture.coordinator(TestProvider(high, high, high, low, high))
        for count in [2, 3, 3, 3, 3] {
            await next.refreshAll(force: true)
            #expect(notifications.resetEvents.count == count)
        }
        #expect(next.recentResetEvents.isEmpty)
        #expect(notifications.resetEvents.allSatisfy { $0.id == event.id })
        next.stop()
        let last = fixture.coordinator(TestProvider(low, high))
        await last.refreshAll()
        await last.refreshAll(force: true)
        #expect(notifications.resetEvents.count == 3)
        last.stop()
    }

    @Test func retriedResetUsesCurrentRemainingAndKeepsIdentity() async throws {
        let fixture = Fixture(alerts: true)
        fixture.notifications.resetResults = [.unauthorized, .delivered]
        let chat = TestProvider(snapshot([window(40)]), snapshot([window(100)]), snapshot([window(98)]))
        let coordinator = fixture.coordinator(chat)
        defer { coordinator.stop() }
        for _ in 1...3 { await coordinator.refreshAll(force: true) }
        let attempts = fixture.notifications.resetEvents
        #expect(attempts.count == 2)
        #expect(attempts.first?.id == attempts.last?.id)
        let retry = try #require(attempts.last)
        #expect(retry.currentRemainingPercent == 98)
        #expect(NotificationManager.resetContent(for: retry).title.contains("98%"))
        #expect(coordinator.recentResetEvents.count == 1)
    }

    @Test func credentialChangeCancelsInFlightAndIsolatesAnonymousState() async throws {
        let fixture = Fixture(alerts: true)
        fixture.settings.enabledProviders = [.geminiWeb]
        let first = ProviderSnapshot(provider: .geminiWeb, status: .connected, sourceDescription: "web",
                                     windows: [QuotaWindow(id: "five-hour", label: "5 小时", usedPercent: 90)],
                                     fetchedAt: at(0))
        let stale = ProviderSnapshot(provider: .geminiWeb, status: .connected, sourceDescription: "web",
                                     windows: [QuotaWindow(id: "five-hour", label: "5 小时", usedPercent: 95)],
                                     fetchedAt: at(60))
        let fresh = ProviderSnapshot(provider: .geminiWeb, status: .connected, sourceDescription: "web",
                                     windows: [QuotaWindow(id: "five-hour", label: "5 小时", usedPercent: 0)],
                                     fetchedAt: at(120))
        let provider = TestProvider(first, stale, fresh)
        let coordinator = fixture.coordinator(provider)
        defer { coordinator.stop() }
        // First account (anonymous) records 90% used (10% remaining).
        await coordinator.refresh(provider: .geminiWeb)
        #expect(coordinator.snapshots[.geminiWeb]?.primaryWindow?.remainingPercent == 10)
        // Start an in-flight fetch for the old account.
        provider.blockNext = true
        let staleFetch = Task { await coordinator.refresh(provider: .geminiWeb) }
        try await waitFor { provider.calls == 2 }
        // User logs into a new account while the old request is still in-flight.
        fixture.time.advance(120)
        let replacement = Task { await coordinator.refreshAfterCredentialChange(provider: .geminiWeb) }
        try await waitFor { provider.calls == 3 }
        // Let the stale old-account request return after credential change.
        provider.release()
        await replacement.value
        await staleFetch.value
        // New account's 100% remaining wins, stale 5% is ignored, and no false cross-account reset fires.
        #expect(coordinator.snapshots[.geminiWeb]?.primaryWindow?.remainingPercent == 100)
        #expect(coordinator.recentResetEvents.isEmpty)
        #expect(fixture.notifications.resetEvents.isEmpty)
        #expect(coordinator.usageSummary(for: .geminiWeb, now: at(120)).totalBurn24h == 0)
    }

    @Test func antigravityDistinctPoolsWithSameDisplayName() throws {
        let payload = #"""
        {"status":"SUCCESS","command":{"name":"/usage","data":{"groups":[
            {"id":"gemini-a","name":"Gemini A","buckets":[{"window":"5h","remaining_fraction":0.0}]},
            {"id":"gemini-b","name":"Gemini B","buckets":[{"window":"5h","remaining_fraction":0.8}]}
        ]}}}
        """#
        let first = AntigravityUsageParser.parse(stdout: Data(payload.utf8), now: at(0))
        #expect(first.windows.count == 2)
        #expect(Set(first.windows.compactMap(\.poolID)) == ["gemini-a", "gemini-b"])
        #expect(first.hasAnyAvailablePool)
        let recommendation = SmartRecommendationEngine.recommend(from: [first], now: at(0))
        #expect(recommendation.recommendedProvider == .antigravity)

        // Both pools record independent 24h consumption without collapsing under the shared "Gemini" label.
        let store = QuotaHistoryStore(defaults: InMemoryKeyValueStore(), now: at(0))
        let initial = AntigravityUsageParser.parse(stdout: Data(#"""
        {"status":"SUCCESS","command":{"name":"/usage","data":{"groups":[
            {"id":"gemini-a","name":"Gemini A","buckets":[{"window":"5h","remaining_fraction":0.9}]},
            {"id":"gemini-b","name":"Gemini B","buckets":[{"window":"5h","remaining_fraction":0.8}]}
        ]}}}
        """#.utf8), now: at(0))
        let later = AntigravityUsageParser.parse(stdout: Data(#"""
        {"status":"SUCCESS","command":{"name":"/usage","data":{"groups":[
            {"id":"gemini-a","name":"Gemini A","buckets":[{"window":"5h","remaining_fraction":0.7}]},
            {"id":"gemini-b","name":"Gemini B","buckets":[{"window":"5h","remaining_fraction":0.5}]}
        ]}}}
        """#.utf8), now: at(1800))
        store.record(snapshot: initial, now: at(0))
        store.record(snapshot: later, now: at(1800))
        let summary = store.usageSummary(for: .antigravity, now: at(1800))
        #expect(abs(summary.totalBurn24h - 50) < 0.01)
    }
}
