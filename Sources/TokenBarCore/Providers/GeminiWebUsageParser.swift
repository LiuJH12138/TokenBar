import Foundation

public struct GeminiWebUsageParser: Sendable {
    public struct ProgressBar: Codable, Sendable, Equatable {
        public let label: String
        public let valueNow: Double
        public let valueMax: Double
        public let ariaLabel: String

        public init(label: String = "", valueNow: Double, valueMax: Double = 100, ariaLabel: String = "") {
            self.label = label
            self.valueNow = valueNow
            self.valueMax = valueMax
            self.ariaLabel = ariaLabel
        }
    }

    public init() {}

    public func parse(bodyText: String, progressBars: [ProgressBar] = [], url: URL, title: String = "",
                      now: Date = .now, calendar: Calendar = .current) -> ProviderSnapshot {
        func result(_ status: ProviderAuthStatus, _ message: String?, plan: String? = nil,
                    windows: [QuotaWindow] = []) -> ProviderSnapshot {
            ProviderSnapshot(provider: .geminiWeb, planTitle: plan, status: status, statusMessage: message,
                             sourceDescription: "gemini.google.com/usage", windows: windows, fetchedAt: now)
        }
        if url.host?.lowercased() == "accounts.google.com" {
            return result(.needsAuth, "请在设置中登录 Google，再同步 Gemini 网页额度。")
        }
        guard url.scheme == "https", url.host?.lowercased() == "gemini.google.com",
              url.pathComponents.contains("usage") else {
            return result(.degraded, "未打开 Gemini 用量页，请在设置中检查 Google 登录状态。")
        }
        let plan = match(#"\b(Google\s+(?:One\s+AI(?:\s+(?:Premium|Pro|Ultra))?|AI\s+(?:Ultra|Pro|Plus))|Gemini\s+Advanced)\b"#,
                         in: title + "\n" + bodyText)?.first
        var lines: [String] = []
        for line in bodyText.components(separatedBy: .newlines).compactMap({ nonempty($0) }) {
            if let last = lines.last, usedPercent(last) == nil, usedPercent(line) == nil,
               usedPercent(last + " " + line) != nil {
                lines[lines.count - 1] = last + " " + line
            } else { lines.append(line) }
        }
        let headings = lines.indices.filter { cadence(lines[$0]) != nil }
        let entries = lines.indices.compactMap { index -> (index: Int, used: Double)? in
            usedPercent(lines[index]).map { (index, $0) }
        }
        func context(for index: Int) -> String {
            guard entries.indices.contains(index) else { return "" }
            let start = entries[index].index
            let nextEntry = index + 1 < entries.count ? entries[index + 1].index : lines.count
            let end = min(nextEntry, headings.first(where: { $0 > start }) ?? lines.count)
            let heading = start > 0 && resetHint(lines[start - 1], now: now, calendar: calendar) == nil ? lines[start - 1] : ""
            return ([heading] + Array(lines[start..<end])).joined(separator: "\n")
        }

        var windows: [QuotaWindow] = []
        func append(used: Double, details: String) {
            guard used.isFinite, (0...100).contains(used) else { return }
            let firstLine = details.components(separatedBy: .newlines).first(where: { !$0.isEmpty }) ?? details
            let period = cadence(firstLine) ?? details.components(separatedBy: .newlines).compactMap(cadence).first
            let baseID = period?.id ?? (windows.isEmpty ? "primary" : "window-\(windows.count + 1)")
            let id = windows.contains(where: { $0.id == baseID }) ? "\(baseID)-\(windows.count + 1)" : baseID
            let hint = resetHint(details, now: now, calendar: calendar)
            let fallback = details.components(separatedBy: .newlines).first { match(#"重置|reset"#, in: $0) != nil }
            let fallbackLabel = windows.isEmpty ? "短期配额" : "周期配额 \(windows.count + 1)"
            windows.append(QuotaWindow(id: id, label: period?.label ?? fallbackLabel, usedPercent: used,
                                       windowDurationSeconds: period?.duration, resetAt: hint,
                                       resetTextFallback: fallback, isLimitReached: used >= 100))
        }
        for (index, bar) in progressBars.enumerated() {
            guard bar.valueMax.isFinite && bar.valueMax > 0 else { continue }
            let local = [bar.ariaLabel, bar.label].filter { !$0.isEmpty }.joined(separator: "\n")
            var details = [local, context(for: index)].filter { !$0.isEmpty }.joined(separator: "\n")
            if entries.isEmpty {
                if headings.count == progressBars.count {
                    let end = index + 1 < headings.count ? headings[index + 1] : lines.count
                    details += "\n" + lines[headings[index]..<end].joined(separator: "\n")
                } else if progressBars.count == 1 { details += "\n" + bodyText }
            }
            let percentage = bar.valueNow / bar.valueMax * 100
            let remaining = match(#"剩余|remaining|available|left"#, in: local) != nil
            let used = usedPercent(local) ?? (entries.indices.contains(index) ? entries[index].used : nil)
            append(used: used ?? (remaining ? 100 - percentage : percentage), details: details)
        }
        if windows.isEmpty {
            for (index, entry) in entries.enumerated() { append(used: entry.used, details: context(for: index)) }
        }
        if !windows.isEmpty { return result(.connected, nil, plan: plan, windows: windows) }
        if match(#"within (?:your |the )?(?:usage )?limits?|healthy|no (?:usage )?limits? (?:reached|exceeded)|未(?:达|超)(?:到|出|过)?(?:使用|用量|额度)?(?:上限|限额|限制)|正常|额度充足|用量充足|在.{0,8}(?:限额|限制|额度)(?:内|以内)"#, in: bodyText) != nil {
            return result(.connected, "当前用量在限额内，网页未提供具体百分比。", plan: plan)
        }
        return result(.degraded, "网页暂未显示可读的用量信息。", plan: plan)
    }

    private func cadence(_ text: String) -> (id: String, label: String, duration: Double)? {
        if match(#"(?:\bin\s+\d|后重置|後重置)"#, in: text) != nil { return nil }
        if match(#"(?:5\s*(?:小时|小時|[- ]?hours?|h\b)|five[- ]hour)"#, in: text) != nil {
            return ("five-hour", "5 小时", 18_000)
        }
        if match(#"(?:24\s*(?:小时|小時|[- ]?hours?)|daily|每天|每日|当天)"#, in: text) != nil {
            return ("daily", "24 小时", 86_400)
        }
        if match(#"(?:7\s*(?:天|[- ]?days?)|weekly|每周|每週|本周|本週|周配额|週配額)"#, in: text) != nil {
            return ("weekly", "7 天", 604_800)
        }
        return nil
    }

    private func usedPercent(_ text: String) -> Double? {
        let quantity = #"(\d+(?:\.\d+)?)\s*[%％]"#
        for (word, remaining) in [(#"已使用|已用|已消耗|used|consumed"#, false), (#"剩余|可用|remaining|left|available"#, true)] {
            let prefix = "(?:" + word + #")\s*[:：]?\s*"# + quantity
            let suffix = quantity + #"\s*(?:of\b[^%\n]{0,60}?\s+)?(?:"# + word + ")"
            if let groups = match(prefix, in: text) ?? match(suffix, in: text),
               let value = Double(groups[1]), (0...100).contains(value) {
                return remaining ? 100 - value : value
            }
        }
        return nil
    }

    private func resetHint(_ text: String, now: Date, calendar: Calendar) -> Date? {
        let relative = [
            #"(?:resets?\s+)?\bin\s+(\d+)\s*(?:hours?|hrs?|h)\b(?:\s*(\d+)\s*(?:minutes?|mins?|m)\b)?"#,
            #"(\d+)\s*(?:小时|小時)(?:\s*(\d+)\s*(?:分钟|分鐘))?\s*(?:后|後)重置"#,
            #"(?:resets?\s+)?\bin\s+(\d+)\s*(?:minutes?|mins?|m)\b"#,
            #"(\d+)\s*(?:分钟|分鐘)\s*(?:后|後)重置"#
        ]
        for (index, pattern) in relative.enumerated() {
            guard let groups = match(pattern, in: text), let value = Double(groups[1]) else { continue }
            let minutes = index < 2 ? value * 60 + (Double(groups[2]) ?? 0) : value
            guard minutes <= 525_600 else { continue }
            return now.addingTimeInterval(minutes * 60)
        }
        let clock = #"(今天|明天|resets?\s+at)\s*(\d{1,2}):(\d{2})(?:\s*(am|pm))?"#
        guard let groups = match(clock, in: text), var hour = Int(groups[2]), let minute = Int(groups[3]),
              hour < 24, minute < 60 else { return nil }
        if !groups[4].isEmpty {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (groups[4].lowercased() == "pm" ? 12 : 0)
        }
        guard let today = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
        let tomorrow = groups[1] == "明天" || (groups[1] != "今天" && today < now)
        return tomorrow ? calendar.date(byAdding: .day, value: 1, to: today) : today
    }

    private func match(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let result = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<result.numberOfRanges).map {
            Range(result.range(at: $0), in: text).map { String(text[$0]) } ?? ""
        }
    }
}
