import Foundation
import JavaScriptCore
import Testing
@testable import TokenBarCore

private let usageURL = URL(string: "https://gemini.google.com/usage")!
private let noon = Date(timeIntervalSince1970: 1_767_268_800) // 2026-01-01 12:00 UTC
private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

@Test(arguments: [
    ("已使用 32%\n2 小时 15 分钟后重置", 32, 135),
    ("剩余 68%\n45 分钟后重置", 32, 45),
    ("32% used\nResets in 2h 15m", 32, 135),
    ("68% remaining\nResets in 45 min", 32, 45),
    ("32% of your quota used\nResets in 3 hours", 32, 180)
])
func relativeWebUsage(example: (String, Int, Int)) throws {
    let result = GeminiWebUsageParser().parse(bodyText: "Google AI Ultra\n" + example.0, url: usageURL, now: noon)
    #expect(result.planTitle == "Google AI Ultra")
    #expect(result.status == .connected)
    let window = try #require(result.primaryWindow)
    #expect(window.usedPercent == Double(example.1))
    #expect(window.resetAt == noon.addingTimeInterval(Double(example.2 * 60)))
}

@Test(arguments: [
    ("今天 18:00 重置", 6 * 60),
    ("明天 09:30 重置", 21 * 60 + 30),
    ("Resets at 6:00 PM", 6 * 60),
    ("Resets at 18:00", 6 * 60),
    ("Resets at 6:00 AM", 18 * 60),
    ("Resets at 12:00 AM", 12 * 60)
])
func webClock(example: (String, Int)) throws {
    let result = GeminiWebUsageParser().parse(bodyText: "Gemini Advanced\n\(example.0)",
        progressBars: [.init(label: "5-hour limit", valueNow: 1, valueMax: 4, ariaLabel: "remaining")],
        url: usageURL, now: noon, calendar: utc)
    let window = try #require(result.primaryWindow)
    #expect(result.planTitle == "Gemini Advanced")
    #expect(window.usedPercent == 75)
    #expect(window.windowDurationSeconds == 18000)
    #expect(window.resetAt == noon.addingTimeInterval(Double(example.1 * 60)))
}

@Test func webMultipleWindows() throws {
    let result = GeminiWebUsageParser().parse(bodyText: """
    Google AI Pro
    5 小时窗口
    已使用 32%
    45 分钟后重置
    每周限额
    剩余 9%
    明天 09:30 重置
    """, url: usageURL, now: noon, calendar: utc)
    #expect(result.windows.map(\.id) == ["five-hour", "weekly"])
    #expect(result.windows.map(\.usedPercent) == [32, 91])
    #expect(result.windows.map(\.resetAt) == [noon.addingTimeInterval(2700), noon.addingTimeInterval(77400)])
}

@Test func webSessionAndMissingMetrics() {
    let parser = GeminiWebUsageParser()
    let redirect = URL(string: "https://accounts.google.com/v3/signin")!
    #expect(parser.parse(bodyText: "10% used", url: redirect).status == .needsAuth)
    for text in ["用量正常", "未达到使用上限", "You are within your usage limits"] {
        let result = parser.parse(bodyText: text, url: usageURL, title: "Google One AI Premium")
        #expect(result.status == .connected)
        #expect(result.planTitle == "Google One AI Premium")
        #expect(result.headlineRemainingPercent == nil)
    }
    #expect(parser.parse(bodyText: "Loading...", url: usageURL).status == .degraded)
    #expect(parser.parse(bodyText: "节省 50%", url: usageURL).windows.isEmpty)
    #expect(parser.parse(bodyText: "", progressBars: [.init(valueNow: 10, valueMax: 0)], url: usageURL).windows.isEmpty)
    #expect(parser.parse(bodyText: "已使用 32%\n下周一重置", url: usageURL).primaryWindow?.resetTextFallback == "下周一重置")
}

@Test func separateDOMLabelsAndMultipleProgressBars() {
    let parser = GeminiWebUsageParser()
    let split = parser.parse(bodyText: "Google AI Pro\n已使用\n32%\n5 小时后重置", url: usageURL, now: noon)
    #expect(split.primaryWindow?.remainingPercent == 68)
    #expect(split.primaryWindow?.windowDurationSeconds == nil)
    let aria = parser.parse(bodyText: "5-hour limit\nResets in 45 min\nWeekly limit\nResets in 3 hours",
                            progressBars: [.init(valueNow: 10), .init(valueNow: 75)], url: usageURL, now: noon)
    #expect(aria.windows.map(\.id) == ["five-hour", "weekly"])
    #expect(aria.windows.map(\.resetAt) == [noon.addingTimeInterval(2700), noon.addingTimeInterval(10800)])
}

@Test(arguments: [
    ("12,5% used", 12.5), ("已用 12,5％", 12.5), (".5% used", 0.5),
    ("剩餘 10%", 90.0), ("剩余 10.25%", 89.75), ("可用 7%", 93.0),
    ("0% consumed", 0.0), ("100% remaining", 0.0)
])
func webDecimalAndRemainingPercentages(example: (String, Double)) throws {
    let result = GeminiWebUsageParser().parse(bodyText: example.0, url: usageURL)
    let window = try #require(result.primaryWindow)
    #expect(window.usedPercent == example.1)
}

@Test(arguments: [
    "-5% used", "−5% used", "已用 -5%", "1,000% used", "used 1,000%", "1000% used",
    "unused 60%", "60% unused", "unavailable 60%", "101% remaining", "使用了 1234.25% used",
    "用量不正常", "用量并不正常", "unhealthy", "usage is not healthy", "not within your usage limits", "不在额度内"
])
func webDoesNotInventValidMetrics(text: String) {
    let result = GeminiWebUsageParser().parse(bodyText: text, url: usageURL)
    #expect(result.status == .degraded)
    #expect(result.windows.isEmpty)
}

@Test(arguments: [
    ("1.5 小时后重置", 90), ("Resets in 1.5 hours", 90), ("Resets in 1h30m", 90),
    ("Resets in 1 hour and 30 minutes", 90), ("Resets in 1 day 2 hours 3 minutes", 1563),
    ("2 天 3 小時 4 分鐘後重置", 3064), ("1天后重置", 1440), ("Resets in 7 days", 10080),
    ("Resets tomorrow at 6:00 PM", 1800), ("Resets at 6:00 PM tomorrow", 1800),
    ("tomorrow 08:15", 1215), ("明天上午 9:30 重置", 1290), ("今天下午3:05重置", 185),
    ("明天 上午12:00 重置", 720), ("明天下午 12:00 重置", 1440)
])
func webDetailedResetTimes(example: (String, Int)) throws {
    let result = GeminiWebUsageParser().parse(bodyText: "30% used\n" + example.0, url: usageURL, now: noon, calendar: utc)
    let window = try #require(result.primaryWindow)
    #expect(window.resetAt == noon.addingTimeInterval(TimeInterval(example.1 * 60)))
    #expect(window.windowDurationSeconds == nil)
}

@Test(arguments: ["Resets at 24:60", "明天 24:00 重置", "今天 10:60 重置", "Resets at 13:30 PM",
                  "Resets at 10:600", "Resets in -5 hours", "9999999 分钟后重置"])
func webInvalidResetIsUnknown(text: String) throws {
    let result = GeminiWebUsageParser().parse(bodyText: "30% used\n" + text, url: usageURL, now: noon, calendar: utc)
    let window = try #require(result.primaryWindow)
    #expect(window.resetAt == nil)
}

@Test(arguments: ["15 hours", "17天", "124 小时", "1.5 hours", "15h", "1.7 days"])
func webCadenceRequiresWholeNumber(text: String) throws {
    let result = GeminiWebUsageParser().parse(bodyText: text + " 20% used", url: usageURL)
    let window = try #require(result.primaryWindow)
    #expect(window.windowDurationSeconds == nil)
}

@Test(arguments: [
    ("5-hour limit 20% used · Resets in 7 days", "five-hour", 604_800),
    ("7 天配额 已用20% 5 小时后重置", "weekly", 18_000),
    ("Daily 20% used · Resets in 1h30m", "daily", 5_400),
    ("5 小时窗口 1.5 小时后重置 已用 20%", "five-hour", 5_400)
])
func webSeparatesCadenceAndResetOnSameLine(example: (String, String, Int)) throws {
    let result = GeminiWebUsageParser().parse(bodyText: example.0, url: usageURL, now: noon, calendar: utc)
    let window = try #require(result.primaryWindow)
    #expect(window.id == example.1)
    #expect(window.resetAt == noon.addingTimeInterval(TimeInterval(example.2)))
}

@Test func webJoinsReorderedProgressBarsAndRetainsUnmatchedText() {
    let result = GeminiWebUsageParser().parse(bodyText: """
    5-hour limit
    20% used
    Resets in 30 minutes
    Daily quota
    30% used
    Resets in 90 minutes
    Weekly quota
    10% remaining
    Resets in 2 days
    """, progressBars: [
        .init(label: "Weekly quota", valueNow: 10, ariaLabel: "remaining"),
        .init(label: "Loading", valueNow: 95),
        .init(label: "5-hour limit", valueNow: 20, ariaLabel: "used")
    ], url: usageURL, now: noon)
    #expect(result.windows.map(\.id) == ["five-hour", "daily", "weekly"])
    #expect(result.windows.map(\.usedPercent) == [20, 30, 90])
    #expect(result.windows.map(\.resetAt) == [noon.addingTimeInterval(1800), noon.addingTimeInterval(5400),
                                              noon.addingTimeInterval(172800)])
}

@Test func webProgressNeedsQuotaSemanticsAndFiniteBounds() {
    let result = GeminiWebUsageParser().parse(bodyText: "", progressBars: [
        .init(label: "Loading", valueNow: 10), .init(valueNow: 10), .init(label: "Usage", valueNow: -1),
        .init(label: "Quota", valueNow: 101), .init(label: "Weekly", valueNow: .nan),
        .init(label: "Day", valueNow: 1, valueMax: .infinity), .init(label: "可用", valueNow: 25)
    ], url: usageURL)
    #expect(result.windows.map(\.usedPercent) == [75])
    let textAndBar = GeminiWebUsageParser().parse(bodyText: "5-hour limit\n20% used", progressBars: [
        .init(label: "每周配额", valueNow: 17, ariaLabel: "剩餘")
    ], url: usageURL)
    #expect(textAndBar.windows.map(\.id) == ["five-hour", "weekly"])
    #expect(textAndBar.windows.map(\.usedPercent) == [20, 83])
}

@Test func webBoundsAdversarialInputs() {
    let text = String(repeating: "9", count: 12_000) + "\n" + String(repeating: " ", count: 12_000) + "\n已用 25%"
    let start = ContinuousClock.now
    let result = GeminiWebUsageParser().parse(bodyText: text, url: usageURL)
    #expect(start.duration(to: .now) < .seconds(1))
    #expect(result.primaryWindow?.usedPercent == 25)
    let many = GeminiWebUsageParser().parse(bodyText: String(repeating: "used 1%\n", count: 1_000),
        progressBars: Array(repeating: .init(label: "Weekly quota", valueNow: 20), count: 1_000), url: usageURL)
    #expect(!many.windows.isEmpty && many.windows.count <= 64)
}

@Test func webExtractionRejectsLoadingAndNonFiniteBars() throws {
    let context = try #require(JSContext())
    context.evaluateScript(#"""
    const location = {href:'https://gemini.google.com/usage?secret=hidden', origin:'https://gemini.google.com', pathname:'/usage'};
    function bar(attrs, text = '', tagName = 'PROGRESS') {
        return {tagName, getAttribute: key => attrs[key] ?? null, closest: () => null, parentElement: {innerText:text}};
    }
    const bars = [
        bar({value:'0.1'}, 'Loading...'),
        bar({value:'0.5', 'aria-label':'Loading'}, 'Weekly usage'),
        bar({value:'Infinity'}, 'Daily quota'),
        bar({value:'1', max:'Infinity'}, 'Weekly quota'),
        bar({value:'2', max:'1'}, 'Weekly quota'),
        bar({'aria-valuenow':'75', 'aria-label':'可用'}, '每周额度', 'DIV'),
        bar({value:'0.3','aria-labelledby':'label'})
    ];
    const document = {title:'Google AI Pro', body:{innerText:''}, querySelectorAll: () => bars,
                      getElementById: id => ({textContent: '5-hour quota ' + 'X'.repeat(2000)})};
    """#)
    let raw = try #require(context.evaluateScript(GeminiWebPage.extraction)?.toString())
    let page = try JSONDecoder().decode(GeminiWebPage.self, from: Data(raw.utf8))
    #expect(page.progressBars.map(\.valueNow) == [75, 0.3])
    #expect(page.progressBars.allSatisfy { $0.label.utf16.count <= 512 && $0.ariaLabel.utf16.count <= 512 })
    #expect(page.url.query == nil)
    context.evaluateScript(#"""
    bars.length = 0;
    for (let i = 0; i < 500; i++) bars.push(bar({value:'0.1', 'aria-label': 'Quota ' + 'A'.repeat(2048)}));
    """#)
    let many = try #require(context.evaluateScript(GeminiWebPage.extraction)?.toString())
    let bounded = try JSONDecoder().decode(GeminiWebPage.self, from: Data(many.utf8))
    #expect(!bounded.progressBars.isEmpty && bounded.progressBars.count <= 64)
    #expect(bounded.progressBars.allSatisfy { $0.ariaLabel.utf16.count <= 512 })
}

private func webSnapshot(_ status: ProviderAuthStatus = .connected, used: Double = 25, at: Date = .now) -> ProviderSnapshot {
    ProviderSnapshot(provider: .geminiWeb, planTitle: "Google AI Pro", status: status,
                     sourceDescription: "gemini.google.com/usage", windows: status == .connected
                        ? [QuotaWindow(id: "daily", label: "Daily", usedPercent: used)] : [], fetchedAt: at)
}

@MainActor private final class WebSessionFixture: GeminiWebSession {
    var replies: [WebReadResult] = []
    var pause = false
    var pending: [CheckedContinuation<WebReadResult, Never>] = []
    var reads = 0
    var resets = 0
    var clears = 0
    var holdClear = false
    var clearing: CheckedContinuation<Void, Never>?

    func read() async -> WebReadResult {
        reads += 1
        if pause { return await withCheckedContinuation { pending.append($0) } }
        return replies.isEmpty ? .failure(.permanent) : replies.removeFirst()
    }

    func reset() { resets += 1 }
    func clearData() async {
        clears += 1
        if holdClear { await withCheckedContinuation { clearing = $0 } }
    }

    // Deliberately complete after cancellation to simulate a late WebKit callback.
    func complete(_ snapshot: ProviderSnapshot) {
        pause = false
        for continuation in pending { continuation.resume(returning: .success(snapshot)) }
        pending.removeAll()
    }

    func waitFor(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while !condition() && ContinuousClock.now < deadline { await Task.yield() }
        #expect(condition())
    }
}

@MainActor @Test func webCoalescesReadersAndCancelsOnlyOneWaiter() async {
    let session = WebSessionFixture()
    session.pause = true
    let fetcher = GeminiWebFetcher(session: session, retryDelay: .zero)
    var started = 0
    var ended = false
    let first = Task {
        started += 1
        let snapshot = await fetcher.fetchSnapshot()
        ended = true
        return snapshot
    }
    let second = Task {
        started += 1
        return await fetcher.fetchSnapshot()
    }
    await session.waitFor { started == 2 && !session.pending.isEmpty }
    #expect(session.reads == 1)
    first.cancel()
    await session.waitFor { ended }
    #expect(session.resets == 0)
    let fresh = webSnapshot()
    session.complete(fresh)
    #expect(await first.value.status == .error)
    #expect(await second.value == fresh)
    #expect(session.reads == 1)
}

@MainActor @Test func webLogoutRejectsLateCompletionAndKeepsNewSession() async {
    let session = WebSessionFixture()
    let fetcher = GeminiWebFetcher(session: session, retryDelay: .zero)
    session.pause = true
    let stale = Task { await fetcher.fetchSnapshot() }
    await session.waitFor { !session.pending.isEmpty }
    await fetcher.clearWebSession()
    #expect(session.resets == 1 && session.clears == 1)
    session.pause = false
    let new = webSnapshot(used: 77)
    session.replies = [.success(new)]
    #expect(await fetcher.fetchSnapshot() == new)
    session.complete(webSnapshot(used: 20))
    #expect(await stale.value.status == .needsAuth)
    session.replies = [.failure(.network), .failure(.network)]
    let history = await fetcher.fetchSnapshot()
    #expect(history.windows == new.windows)
    #expect(history.fetchedAt == new.fetchedAt)
    #expect(history.status == .degraded && history.isEstimated)
    #expect(history.statusMessage?.contains("缓存") == true)
}

@MainActor @Test func webNeedsAuthDuringRetryErasesCache() async {
    let session = WebSessionFixture()
    let fetcher = GeminiWebFetcher(session: session, retryDelay: .zero)
    session.replies = [.success(webSnapshot()), .failure(.network), .success(webSnapshot(.needsAuth)),
                       .failure(.network), .failure(.network)]
    #expect(await fetcher.fetchSnapshot().status == .connected)
    #expect(await fetcher.fetchSnapshot().status == .needsAuth)
    #expect(session.resets == 1)
    let subsequent = await fetcher.fetchSnapshot()
    #expect(subsequent.status == .error && subsequent.windows.isEmpty)
}

@MainActor @Test func webNeverUsesCacheForCancellationOrDeterministicErrors() async {
    for reason in [WebFailure.cancelled, .permanent, .timeout] {
        let session = WebSessionFixture()
        let fetcher = GeminiWebFetcher(session: session, retryDelay: .zero)
        session.replies = [.success(webSnapshot()), .failure(reason)]
        #expect(await fetcher.fetchSnapshot().status == .connected)
        let result = await fetcher.fetchSnapshot()
        #expect(session.reads == 2)
        #expect(result.status == .error && result.windows.isEmpty)
    }
}

@MainActor @Test func webLastCancellationStopsReadAndDiscardedResultCannotPopulateCache() async {
    let session = WebSessionFixture()
    let fetcher = GeminiWebFetcher(session: session, retryDelay: .zero)
    session.pause = true
    let current = Task { await fetcher.fetchSnapshot() }
    await session.waitFor { !session.pending.isEmpty }
    current.cancel()
    await session.waitFor { session.resets == 1 }
    session.complete(webSnapshot())
    #expect(await current.value.status == .error)
    session.replies = [.failure(.network), .failure(.network)]
    #expect(await fetcher.fetchSnapshot().windows.isEmpty)
}

@MainActor @Test func webRecoversAfterProcessExitAndRejectsExpiredHistory() async {
    let session = WebSessionFixture()
    let fetcher = GeminiWebFetcher(session: session, retryDelay: .zero)
    let old = webSnapshot(at: Date.now.addingTimeInterval(-1801))
    session.replies = [.failure(.terminated), .success(old), .failure(.network), .failure(.network)]
    #expect(await fetcher.fetchSnapshot() == old)
    #expect(session.resets == 1)
    #expect(await fetcher.fetchSnapshot().status == .error)
    #expect(session.reads == 4)
}

@Test(arguments: [
    (NSURLErrorDomain, NSURLErrorCancelled, WebFailure.cancelled),
    ("WebKitErrorDomain", 102, .cancelled),
    ("UnexpectedDomain", 102, .permanent),
    ("UnexpectedDomain", NSURLErrorCancelled, .permanent),
    (NSURLErrorDomain, NSURLErrorCannotFindHost, .network),
    (NSURLErrorDomain, NSURLErrorTimedOut, .network),
    (NSURLErrorDomain, NSURLErrorNetworkConnectionLost, .network),
    (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted, .permanent)
])
func webFailureClassificationAndPrivacy(example: (String, Int, WebFailure)) throws {
    let url = try #require(URL(string: "https://secret.invalid/private?access_token=secret"))
    let error = NSError(domain: example.0, code: example.1,
                        userInfo: [NSLocalizedDescriptionKey: "private token secret", NSURLErrorFailingURLErrorKey: url])
    #expect(WebFailure(error) == example.2)
    let record = WebNavigationLog(error, stage: .provisional, url: url)
    #expect(record.host == "other")
    #expect(!String(describing: record).contains("secret"))
    let forged = WebNavigationLog(NSError(domain: "secret.invalid", code: 102), stage: .navigation, url: usageURL)
    #expect(forged.host == "gemini.google.com")
    #expect(forged.domain == "other")
}

@Test func webDOMWaitsForMatchingCommitAndLoginStability() throws {
    let accounts = try #require(URL(string: "https://accounts.google.com/signin"))
    let old = NSObject()
    let active = NSObject()
    let start = ContinuousClock.now
    var navigation = WebNavigationState()
    navigation.begin(active)
    #expect(navigation.action(url: usageURL, loading: false, now: start) == .wait)
    navigation.commit(old)
    #expect(navigation.action(url: usageURL, loading: false, now: start) == .wait)
    navigation.commit(active)
    #expect(navigation.action(url: usageURL, loading: true, now: start) == .read)
    #expect(navigation.action(url: accounts, loading: false, now: start) == .wait)
    #expect(navigation.action(url: accounts, loading: true, now: start + .seconds(1)) == .wait)
    #expect(navigation.action(url: accounts, loading: false, now: start + .seconds(2)) == .wait)
    #expect(navigation.action(url: accounts, loading: false, now: start + .seconds(3)) == .wait)
    #expect(navigation.action(url: accounts, loading: false, now: start + .milliseconds(3500)) == .needsAuth)
    navigation.begin(old)
    #expect(!navigation.owns(active))
    #expect(navigation.action(url: usageURL, loading: false, now: start + .seconds(4)) == .wait)
    navigation.commit(old)
    #expect(navigation.action(url: accounts, loading: false, now: start + .seconds(5)) == .wait)
}

@MainActor @Test func webBackgroundPageDecoding() async throws {
    let raw = #"""
    {"url":"https://gemini.google.com/usage","title":"Google AI Pro","bodyText":"weekly 40% used","progressBars":[]}
    """#
    let snapshot = try #require(await GeminiWebPage.parse(raw))
    #expect(snapshot.primaryWindow?.id == "weekly")
    #expect(snapshot.headlineRemainingPercent == 60)
    #expect(await GeminiWebPage.parse("{invalid}") == nil)
    #expect(await GeminiWebPage.parse(raw + String(repeating: " ", count: 1_048_576)) == nil)
}

@MainActor @Test func webCannotStartNavigationDuringCookieRemoval() async {
    let session = WebSessionFixture()
    let fetcher = GeminiWebFetcher(session: session, retryDelay: .zero)
    session.replies = [.success(webSnapshot()), .failure(.network), .failure(.network)]
    #expect(await fetcher.fetchSnapshot().status == .connected)
    session.holdClear = true
    let clear = Task { await fetcher.clearWebSession() }
    await session.waitFor { session.clearing != nil }
    let during = await fetcher.fetchSnapshot()
    #expect(during.status == .needsAuth && during.windows.isEmpty)
    #expect(session.reads == 1)
    session.clearing?.resume()
    await clear.value
    let after = await fetcher.fetchSnapshot()
    #expect(after.status == .error && after.windows.isEmpty)
}

@Test func webDistinctUnlabelledTextAndLabelledBarStaySeparate() {
    let parser = GeminiWebUsageParser()
    let result = parser.parse(bodyText: "10% used\nResets in 1 hour", progressBars: [
        .init(label: "Weekly quota", valueNow: 70)
    ], url: usageURL, now: noon)
    #expect(result.windows.map(\.usedPercent) == [10, 70])
    #expect(result.windows.map(\.id) == ["primary", "weekly"])
    #expect(result.windows.map(\.resetAt) == [noon.addingTimeInterval(3600), nil])
    let matching = parser.parse(bodyText: "10% used", progressBars: [
        .init(label: "Weekly quota", valueNow: 90, ariaLabel: "remaining")
    ], url: usageURL)
    #expect(matching.windows.map(\.id) == ["weekly"])
}

@Test func webParserBoundsDenseRowsBelowLineLimit() {
    let digits = String(repeating: "9", count: 1_000)
    let repeated = String(repeating: "123456 hours and ", count: 55)
    let text = String(repeating: digits + "\n" + repeated + "\n", count: 48) + "weekly 40% used"
    let start = ContinuousClock.now
    let result = GeminiWebUsageParser().parse(bodyText: text, url: usageURL)
    #expect(start.duration(to: .now) < .seconds(1))
    #expect(result.windows.map(\.id) == ["weekly"])
}

@Test func webDuplicateHeadingLeftByRejectedBarDoesNotHideValidQuota() {
    let result = GeminiWebUsageParser().parse(bodyText: """
    Loading...
    5-hour limit
    Resets in 1h30m
    Daily quota
    20% used
    Weekly quota
    Weekly quota
    """, progressBars: [
        .init(label: "5-hour limit ", valueNow: 25, ariaLabel: "used"),
        .init(label: "Weekly quota\n", valueNow: 10, ariaLabel: "remaining")
    ], url: usageURL, now: noon)
    #expect(result.windows.map(\.id) == ["five-hour", "daily", "weekly"])
    #expect(result.windows.map(\.usedPercent) == [25, 20, 90])
    #expect(result.windows.map(\.resetAt) == [noon.addingTimeInterval(5400), nil, nil])
}
