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
        let body = String(decoding: bodyText.utf16.prefix(100_000), as: UTF16.self)
        let lines = body.split(whereSeparator: \.isNewline).prefix(512).compactMap { raw -> String? in
            guard raw.utf16.count <= 1_024 else { return nil }
            return nonempty(String(raw))
        }
        let plan = Patterns.plan.groups(in: String(title.prefix(512)) + "\n" + lines.joined(separator: "\n"))?.first
        var entries = textEntries(lines, now: now, calendar: calendar)
        merge(progressBars, into: &entries, now: now, calendar: calendar)

        var windows: [QuotaWindow] = []
        var counts: [String: Int] = [:]
        for entry in entries {
            guard let used = entry.used else { continue }
            let ordinal = windows.count + 1
            let base = entry.period?.rawValue ?? (windows.isEmpty ? "primary" : "window-\(ordinal)")
            counts[base, default: 0] += 1
            let id = counts[base] == 1 ? base : "\(base)-\(ordinal)"
            let label = entry.period?.label ?? (windows.isEmpty ? "短期配额" : "周期配额 \(ordinal)")
            windows.append(QuotaWindow(id: id, label: label, usedPercent: used,
                                       windowDurationSeconds: entry.period?.duration, resetAt: entry.reset,
                                       resetTextFallback: entry.fallback, isLimitReached: used >= 100))
        }
        if !windows.isEmpty { return result(.connected, nil, plan: plan, windows: windows) }
        if lines.contains(where: { Patterns.healthy.matches($0) && !Patterns.unhealthy.matches($0) }) {
            return result(.connected, "当前用量在限额内，网页未提供具体百分比。", plan: plan)
        }
        return result(.degraded, "网页暂未显示可读的用量信息。", plan: plan)
    }

    private static let maxEntries = 64

    private enum Period: String {
        case fiveHour = "five-hour", daily, weekly

        var label: String {
            switch self {
            case .fiveHour: "5 小时"
            case .daily: "24 小时"
            case .weekly: "7 天"
            }
        }
        var duration: TimeInterval {
            switch self {
            case .fiveHour: 18_000
            case .daily: 86_400
            case .weekly: 604_800
            }
        }
    }

    private struct Entry {
        var period: Period?
        var used: Double?
        var reset: Date?
        var fallback: String?
        var hasBar = false
    }

    // A row begins with a cadence heading or a percentage. A following reset
    // belongs to that row and must not be mistaken for a new cadence heading.
    private func textEntries(_ lines: [String], now: Date, calendar: Calendar) -> [Entry] {
        var entries: [Entry] = []
        var previous: String?
        for line in lines {
            let period = cadence(line)
            var used = usedPercent(line)
            if used == nil, let previous, line.contains("%") || line.contains("％") ||
                previous.contains("%") || previous.contains("％") {
                used = usedPercent(previous + " " + line)
            }
            previous = used == nil ? line : nil
            let reset = resetHint(line, now: now, calendar: calendar)
            let fallback = Patterns.resetWord.matches(line) ? line : nil
            guard used != nil || period != nil || reset != nil || fallback != nil else { continue }

            if entries.isEmpty || (period != nil && (entries.last?.period != nil || entries.last?.used != nil)) ||
                (used != nil && entries.last?.used != nil) {
                guard entries.count < Self.maxEntries else { break }
                entries.append(Entry())
            }
            let last = entries.count - 1
            if let period { entries[last].period = period }
            if let used { entries[last].used = used }
            if let reset { entries[last].reset = reset }
            if let fallback { entries[last].fallback = fallback }
        }
        return entries
    }

    private func merge(_ bars: [ProgressBar], into entries: inout [Entry], now: Date, calendar: Calendar) {
        let valid = bars.prefix(Self.maxEntries).filter {
            $0.valueNow.isFinite && $0.valueMax.isFinite && $0.valueMax > 0 && (0...$0.valueMax).contains($0.valueNow)
        }
        // Legacy DOMs can expose only ordered headings and anonymous bars.
        // Pair these only when every heading is empty and the counts agree.
        let anonymous = !entries.isEmpty && entries.count == valid.count &&
            entries.allSatisfy { $0.used == nil && $0.period != nil } &&
            valid.allSatisfy { $0.label.isEmpty && $0.ariaLabel.isEmpty }
        for bar in valid {
            let aria = String(bar.ariaLabel.prefix(512))
            let label = String(bar.label.prefix(512))
            let local = aria + "\n" + label
            let period = cadence(aria) ?? cadence(label)
            guard anonymous || period != nil || Patterns.quota.matches(local) else { continue }
            let explicit = usedPercent(aria) ?? usedPercent(label)
            let percentage = bar.valueNow / bar.valueMax * 100
            let direction = Patterns.direction.matches(aria) ? aria : label
            let value = explicit ?? (Patterns.remaining.matches(direction) ? 100 - percentage : percentage)
            let reset = resetHint(local, now: now, calendar: calendar)
            let fallback = local.split(whereSeparator: \.isNewline).first { Patterns.resetWord.matches(String($0)) }.map(String.init)

            let candidates = entries.indices.filter { index in
                let entry = entries[index]
                return !entry.hasBar && (period == nil || entry.period == nil || entry.period == period)
            }
            let exact = candidates.filter { period != nil && entries[$0].period == period }
            let sameValue = candidates.filter { abs((entries[$0].used ?? -1) - value) < 0.001 }
            let match: Int?
            if anonymous { match = candidates.first }
            else if exact.count == 1 { match = exact.first }
            else if sameValue.count == 1 { match = sameValue.first }
            else if candidates.count == 1, let only = candidates.first, entries[only].used == nil {
                match = only
            } else { match = nil }

            if let match {
                entries[match].hasBar = true
                entries[match].period = period ?? entries[match].period
                entries[match].used = explicit ?? entries[match].used ?? value
                entries[match].reset = reset ?? entries[match].reset
                entries[match].fallback = fallback ?? entries[match].fallback
            } else if entries.count < Self.maxEntries && sameValue.isEmpty &&
                        exact.allSatisfy({ entries[$0].used == nil }) {
                // A rejected DOM bar can leave a duplicate heading. Keep the
                // valid metric without guessing which heading owns its reset.
                entries.append(Entry(period: period, used: value, reset: reset, fallback: fallback, hasBar: true))
            }
        }
    }

    private func cadence(_ text: String) -> Period? {
        let heading = Patterns.relativeTrigger.matches(text)
            ? Patterns.relative.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            : text
        if Patterns.fiveHour.matches(heading) { return .fiveHour }
        if Patterns.daily.matches(heading) { return .daily }
        if Patterns.weekly.matches(heading) { return .weekly }
        return nil
    }

    private func usedPercent(_ text: String) -> Double? {
        guard text.contains("%") || text.contains("％") else { return nil }
        let word: String
        let quantity: String
        if let match = Patterns.prefix.groups(in: text) {
            word = match[1]
            quantity = match[2]
        } else if let match = Patterns.suffix.groups(in: text) {
            word = match[2]
            quantity = match[1]
        } else { return nil }
        guard let value = Double(quantity.replacingOccurrences(of: ",", with: ".")), (0...100).contains(value) else { return nil }
        return Patterns.remaining.matches(word) ? 100 - value : value
    }

    private func resetHint(_ text: String, now: Date, calendar: Calendar) -> Date? {
        if Patterns.relativeTrigger.matches(text), let span = Patterns.relative.groups(in: text)?.first {
            let tokens = Patterns.unit.matches(in: span, range: NSRange(span.startIndex..., in: span))
            let source = span as NSString
            var seconds = 0.0
            for token in tokens {
                guard let value = Double(source.substring(with: token.range(at: 1))) else { return nil }
                let unit = source.substring(with: token.range(at: 2)).lowercased()
                switch unit.first {
                case "d", "天": seconds += value * 86_400
                case "h", "小": seconds += value * 3_600
                default: seconds += value * 60
                }
            }
            guard !tokens.isEmpty, seconds <= 365 * 86_400 else { return nil }
            return now.addingTimeInterval(seconds)
        }
        guard let groups = Patterns.clock.groups(in: text), var hour = Int(groups[2]), let minute = Int(groups[3]),
              hour < 24, minute < 60 else { return nil }
        let suffix = groups[4].lowercased()
        if !groups[1].isEmpty || !suffix.isEmpty {
            guard (1...12).contains(hour), groups[1].isEmpty || suffix.isEmpty else { return nil }
            hour = hour % 12 + (groups[1] == "下午" || suffix == "pm" ? 12 : 0)
        }
        guard let today = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
        let context = groups[0].lowercased()
        let explicitTomorrow = context.contains("tomorrow") || context.contains("明天")
        let explicitToday = context.contains("today") || context.contains("今天")
        let tomorrow = explicitTomorrow || (!explicitToday && today < now)
        return tomorrow ? calendar.date(byAdding: .day, value: 1, to: today) : today
    }

    private enum Patterns {
        static func compile(_ pattern: String) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        }

        static let plan = compile(#"\b(?:Google\s{1,8}(?:One\s{1,8}AI(?:\s{1,8}(?:Premium|Pro|Ultra))?|AI\s{1,8}(?:Ultra|Pro|Plus))|Gemini\s{1,8}Advanced)\b"#)
        static let healthy = compile(#"\b(?:within (?:your |the )?(?:usage )?limits?|healthy|no (?:usage )?limits? (?:reached|exceeded))\b|未(?:达|超)(?:到|出|过)?(?:使用|用量|额度)?(?:上限|限额|限制)|正常|额度充足|用量充足|在.{0,8}(?:限额|限制|额度)(?:内|以内)"#)
        static let unhealthy = compile(#"\b(?:unhealthy|not|never)\b|[不非未]\s{0,8}(?:正常|在)|不再|异常|異常"#)
        static let fiveHour = compile(#"(?<![0-9.,-])5\s{0,8}(?:小[时時]|-?hours?\b|h\b)|\bfive[- ]hour\b"#)
        static let daily = compile(#"(?<![0-9.,-])24\s{0,8}(?:小[时時]|-?hours?\b|h\b)|\bdaily\b|每天|每日|当天"#)
        static let weekly = compile(#"(?<![0-9.,-])7\s{0,8}(?:天|-?days?\b|d\b)|\bweekly\b|每[周週]|本[周週]|[周週]配[额額]"#)

        static let remainingWord = #"剩[余餘]|可用|\b(?:remaining|left|available)\b"#
        static let word = #"已使用|已用|已消耗|\b(?:used|consumed)\b|\#(remainingWord)"#
        // A comma can be a decimal separator, but "1,000" is not a percentage.
        // Never restart a match inside a negative, decimal or oversized number.
        static let quantity = #"(?<![0-9.,+−-])([0-9]{1,3}(?:\.[0-9]{1,4}|,[0-9]{1,2})?|\.[0-9]{1,4})\s{0,8}[%％]"#
        static let prefix = compile(#"(\#(word))(?:\s{0,8}[:：])?\s{0,8}\#(quantity)"#)
        static let suffix = compile(#"\#(quantity)\s{0,8}(?:of\b[^%\n]{0,60}?\s{1,8})?(\#(word))"#)
        static let direction = compile(word)
        static let remaining = compile(remainingWord)
        static let quota = compile(#"\#(word)|\b(?:usage|quota|limits?)\b|配[额額]|[额額]度|用量|限[额額]"#)

        static let resetWord = compile(#"重置|\bresets?\b"#)
        static let relativeTrigger = compile(#"重置|\b(?:resets?|in)\b"#)
        static let component = #"(?<![0-9.,+−-])([0-9]{1,6}(?:\.[0-9]{1,4})?)\s{0,8}(days?|d|天|hours?|hrs?|h|小[时時]|minutes?|mins?|m|分[钟鐘])(?![a-z])"#
        static let unit = compile(component)
        static let span = #"\#(component)(?:(?:\s{0,8}(?:and|和|又|,|，))?\s{0,8}\#(component)){0,2}"#
        static let relative = compile(#"(?:\b(?:resets?\s{1,8})?in\s{1,8}|\bresets?\s{1,8})\#(span)|\#(span)\s{0,8}[后後]\s{0,8}重置"#)
        static let clock = compile(#"(?:今天|明天|\b(?:today|tomorrow)(?:\s{1,8}at)?|\bresets?\s{1,8}at|(?=上午|下午))\s{0,8}(上午|下午)?\s{0,8}([0-9]{1,2})[:：]([0-9]{2})(?![0-9])(?:\s{0,8}(am|pm)\b)?(?:\s{1,8}(?:tomorrow|today)\b)?"#)
    }
}

private extension NSRegularExpression {
    func matches(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func groups(in text: String) -> [String]? {
        guard let result = firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let source = text as NSString
        return (0..<result.numberOfRanges).map {
            let range = result.range(at: $0)
            return range.location == NSNotFound ? "" : source.substring(with: range)
        }
    }
}
