import Foundation
import Testing
import TokenBarCore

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
