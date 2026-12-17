import Foundation

public struct QuotaSample: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let provider: ProviderKind
    public let accountID: String?
    public let windowId: String
    public let poolID: String?
    public let windowDurationSeconds: TimeInterval?
    public let usedPercent: Double
    public let remainingPercent: Double
    public let resetAt: Date?

    public init(
        timestamp: Date,
        provider: ProviderKind,
        windowId: String,
        usedPercent: Double,
        remainingPercent: Double,
        resetAt: Date?,
        accountID: String? = nil,
        poolID: String? = nil,
        windowDurationSeconds: TimeInterval? = nil
    ) {
        self.timestamp = timestamp
        self.provider = provider
        self.accountID = accountID
        self.windowId = windowId
        self.poolID = poolID
        self.windowDurationSeconds = windowDurationSeconds
        self.usedPercent = usedPercent
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
    }

    fileprivate var seriesKey: QuotaSeriesKey {
        QuotaSeriesKey(provider: provider, accountID: accountID, windowId: windowId)
    }

    /// Prefer the actual cadence. Older samples only have the provider's window ID.
    private var cadence: TimeInterval {
        if let duration = windowDurationSeconds, duration.isFinite, duration > 0 { return duration }
        let id = windowId.lowercased().replacingOccurrences(of: "_", with: "-")
        if ["primary", "pro", "flash"].contains(id) || id.contains("5h") || id.contains("five-hour") { return 18_000 }
        if id.contains("daily") || id.contains("24h") { return 86_400 }
        if id == "secondary" || id.contains("weekly") || id.contains("7d") { return 604_800 }
        return .greatestFiniteMagnitude
    }

    fileprivate var selectionOrder: (Int, TimeInterval, String) {
        let addon = provider == .chatgpt && !QuotaWindow.isChatBase(windowId)
        return (addon ? 1 : 0, cadence, windowId)
    }
}

/// Both charts use the same reset boundary and zero baseline. An observed correction alone
/// breaks the old rate, but is not enough to charge all of the current usage again.
private struct UsageInterval {
    let start: Date
    let end: Date
    let delta: Double
    let reset: Bool
    var seconds: TimeInterval { end.timeIntervalSince(start) }

    init(_ previous: QuotaSample, _ current: QuotaSample) {
        end = current.timestamp
        let moved = QuotaCycle.resetAdvanced(from: previous.resetAt, to: current.resetAt)
        let fell = current.usedPercent + 1 < previous.usedPercent
        reset = moved || fell
        if reset {
            let boundary = previous.resetAt.flatMap { ($0 >= previous.timestamp && $0 <= current.timestamp) ? $0 : nil }
            let newStart = current.resetAt.flatMap { date in current.windowDurationSeconds.map { date.addingTimeInterval(-$0) } }
                .flatMap { ($0 >= previous.timestamp && $0 <= current.timestamp) ? $0 : nil }
            let recoveredWithoutDate = previous.resetAt == nil && current.resetAt == nil
                && QuotaCycle.recovered(from: previous.remainingPercent, to: current.remainingPercent)
            start = newStart ?? boundary ?? current.timestamp
            delta = moved || boundary != nil || newStart != nil || recoveredWithoutDate ? current.usedPercent : 0
        } else {
            start = previous.timestamp
            delta = max(0, current.usedPercent - previous.usedPercent)
        }
    }

    func overlap(from lower: Date, to upper: Date) -> TimeInterval {
        max(0, min(end, upper).timeIntervalSince(max(start, lower)))
    }
}

public struct WindowBurnMetrics: Equatable, Sendable {
    public let burnRatePerHour: Double?
    public let projectedRemainingAtReset: Double?
    public let estimatedHoursUntilExhausted: Double?
    public let isWindowAverage: Bool

    public init(
        burnRatePerHour: Double? = nil,
        projectedRemainingAtReset: Double? = nil,
        estimatedHoursUntilExhausted: Double? = nil,
        isWindowAverage: Bool = false
    ) {
        self.burnRatePerHour = burnRatePerHour
        self.projectedRemainingAtReset = projectedRemainingAtReset
        self.estimatedHoursUntilExhausted = estimatedHoursUntilExhausted
        self.isWindowAverage = isWindowAverage
    }

    public var formattedBurnRate: String? {
        guard let rate = burnRatePerHour, rate.isFinite, rate >= 0 else { return nil }
        if rate < 0.05 { return "0%/h" }
        if rate >= 10 { return Int(exactly: rate.rounded()).map { "\($0)%/h" } }
        return String(format: "%.1f%%/h", rate)
    }

    public func formattedProjection(window: QuotaWindow, now: Date = .now) -> String? {
        guard let remaining = window.effectiveRemainingPercent else { return nil }
        if remaining <= 0.1 {
            return "已耗尽"
        }
        if let hours = estimatedHoursUntilExhausted, hours.isFinite,
           let resetAt = window.resetAt,
           hours * 3600 < resetAt.timeIntervalSince(now),
           hours > 0 {
            if hours < 1 {
                let mins = max(1, Int((hours * 60).rounded()))
                return "约 \(mins)m 后耗尽"
            }
            return String(format: "约 %.1fh 后耗尽", hours)
        }
        if let projected = projectedRemainingAtReset, (0...100).contains(projected) {
            return "重置时预计剩 \(Int(projected.rounded()))%"
        }
        return nil
    }
}

public struct HourlyBurnBucket: Identifiable, Equatable, Sendable {
    public let id: Int
    public let hourStart: Date
    public let burnPercent: Double
    public let sampleCount: Int

    public init(id: Int, hourStart: Date, burnPercent: Double, sampleCount: Int) {
        self.id = id
        self.hourStart = hourStart
        self.burnPercent = burnPercent
        self.sampleCount = sampleCount
    }
}

public struct ProviderUsageSummary: Equatable, Sendable {
    /// The current local hour and the 23 previous clock hours.
    public let buckets: [HourlyBurnBucket]
    /// Exact rolling 24 hours, including the earlier partial hour outside the displayed bars.
    public let totalBurn24h: Double
    public let peakHourlyBurn: Double
    public let recentSampleCount: Int

    public init(buckets: [HourlyBurnBucket], totalBurn24h: Double, peakHourlyBurn: Double, recentSampleCount: Int) {
        self.buckets = buckets
        self.totalBurn24h = totalBurn24h
        self.peakHourlyBurn = peakHourlyBurn
        self.recentSampleCount = recentSampleCount
    }
}

@MainActor
public final class QuotaHistoryStore {
    private let defaults: any KeyValueStore
    private let writer = CoalescedWrite()
    private let key = "TokenBar.quotaHistory.v2"
    private var series: [QuotaSeriesKey: [QuotaSample]] = [:]
    private static let maxAge: TimeInterval = 48 * 3600
    // At two-minute intervals a full 48 hours needs 1,441 readings per window.
    private static let maxPerSeries = 2_000

    public init(defaults: any KeyValueStore = UserDefaults.standard, now: Date = .now) {
        self.defaults = defaults
        let current = defaults.data(forKey: key)
        guard let data = current ?? defaults.data(forKey: "TokenBar.quotaHistory.v1"),
              let records = try? JSONDecoder().decode([StoredRecord<QuotaSample>].self, from: data) else { return }
        let valid = records.compactMap(\.value).filter {
            Self.valid($0.timestamp, now: now) && (0...100).contains($0.usedPercent)
                && (0...100).contains($0.remainingPercent) && $0.resetAt?.timeIntervalSinceReferenceDate.isFinite != false
        }
        series = Dictionary(grouping: valid, by: \.seriesKey).mapValues {
            Array($0.sorted { $0.timestamp < $1.timestamp }.suffix(Self.maxPerSeries))
        }
        if current == nil || records.count != valid.count { scheduleWrite() }
    }

    private static func valid(_ timestamp: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return age.isFinite && age >= 0 && age <= maxAge
    }

    public func record(snapshot: ProviderSnapshot, now: Date = .now) {
        let timestamp = snapshot.fetchedAt
        guard snapshot.status == .connected, !snapshot.isEstimated, Self.valid(timestamp, now: now) else { return }
        // Series are chronological. A clock rollback can invalidate the tail as well as the head.
        var changed = false
        for key in Array(series.keys) {
            guard let first = series[key]?.first, let last = series[key]?.last,
                  !Self.valid(first.timestamp, now: now) || !Self.valid(last.timestamp, now: now) else { continue }
            series[key]?.removeAll { !Self.valid($0.timestamp, now: now) }
            if series[key]?.isEmpty == true { series[key] = nil }
            changed = true
        }

        let accountID = snapshot.accountID
        for window in snapshot.windows {
            guard let remaining = window.effectiveRemainingPercent else { continue }
            let sample = QuotaSample(timestamp: timestamp, provider: snapshot.provider, windowId: window.id,
                                     usedPercent: 100 - remaining, remainingPercent: remaining, resetAt: window.resetAt,
                                     accountID: accountID, poolID: window.resolvedPoolID(for: snapshot.provider),
                                     windowDurationSeconds: window.windowDurationSeconds)
            let key = sample.seriesKey
            if let last = series[key]?.last {
                let dt = timestamp.timeIntervalSince(last.timestamp)
                guard dt >= 0 else { continue }
                if dt < 50, abs(last.usedPercent - sample.usedPercent) < 0.05, last.resetAt == sample.resetAt,
                   last.poolID == sample.poolID, last.windowDurationSeconds == sample.windowDurationSeconds { continue }
            }
            series[key, default: []].append(sample)
            if series[key, default: []].count > Self.maxPerSeries { series[key]?.removeFirst() }
            changed = true
        }
        if changed { scheduleWrite() }
    }

    public func burnMetrics(for provider: ProviderKind, window: QuotaWindow, accountID: String? = nil,
                            now: Date = .now) -> WindowBurnMetrics {
        guard let remaining = window.effectiveRemainingPercent, now.timeIntervalSinceReferenceDate.isFinite else {
            return WindowBurnMetrics()
        }
        let key = QuotaSeriesKey(provider: provider, accountID: accountID, windowId: window.id)
        let samples = series[key] ?? []
        let cutoff = now.addingTimeInterval(-3 * 3600)
        var consumed = 0.0
        var elapsed = 0.0
        for (previous, current) in zip(samples, samples.dropFirst()) where current.timestamp >= cutoff && current.timestamp <= now {
            let interval = UsageInterval(previous, current)
            if interval.reset {
                consumed = 0
                elapsed = 0
            }
            if interval.reset && interval.seconds == 0 {
                consumed += interval.delta
                continue
            }
            guard interval.reset || interval.seconds > 10 else { continue }
            let overlap = interval.overlap(from: cutoff, to: now)
            consumed += interval.delta * overlap / interval.seconds
            elapsed += overlap
        }

        var rate: Double?
        var isWindowAverage = false
        if elapsed >= 180 {
            rate = consumed > 0.05 ? consumed * 3600 / elapsed : 0
        } else if let duration = window.windowDurationSeconds, let resetAt = window.resetAt {
            let elapsedInWindow = duration - resetAt.timeIntervalSince(now)
            if elapsedInWindow >= 300, elapsedInWindow <= duration, 100 - remaining > 0.2 {
                rate = (100 - remaining) * 3600 / elapsedInWindow
                isWindowAverage = true
            }
        }
        guard let rate, rate.isFinite else { return WindowBurnMetrics() }
        let projected = window.resetAt.map { reset in
            min(100, max(0, remaining - rate * max(0, reset.timeIntervalSince(now) / 3600)))
        }
        return WindowBurnMetrics(burnRatePerHour: rate, projectedRemainingAtReset: projected,
                                 estimatedHoursUntilExhausted: rate > 0.05 ? remaining / rate : nil,
                                 isWindowAverage: isWindowAverage)
    }

    /// A pool can have a simultaneous short and weekly limit. Use only its shortest available
    /// cadence, while still counting independent pools (e.g. Gemini Pro and Flash) separately.
    private func selectedSeries(for provider: ProviderKind, accountID: String?, preferredWindowIds: [String]?,
                                from start: Date, to now: Date) -> [[QuotaSample]] {
        let preferred = Set(preferredWindowIds ?? [])
        var choices: [String: QuotaSample] = [:]
        for (key, samples) in series where key.provider == provider && key.accountID == accountID {
            guard preferred.isEmpty || preferred.contains(key.windowId),
                  let sample = samples.last(where: { $0.timestamp <= now }), sample.timestamp >= start else { continue }
            let pool = sample.poolID ?? QuotaWindow.fallbackPoolID(for: provider, id: key.windowId)
            if let chosen = choices[pool], chosen.selectionOrder <= sample.selectionOrder { continue }
            choices[pool] = sample
        }
        return choices.keys.sorted().compactMap { pool in choices[pool].flatMap { series[$0.seriesKey] } }
    }

    public func usageSummary(for provider: ProviderKind, preferredWindowIds: [String]? = nil, accountID: String? = nil,
                             now: Date = .now, calendar: Calendar = .current) -> ProviderUsageSummary {
        // Anchor once in local time, then step through elapsed hours (including both fall-back hours).
        let validNow = now.timeIntervalSinceReferenceDate.isFinite && (Date.distantPast...Date.distantFuture).contains(now)
        let hour = validNow ? calendar.dateInterval(of: .hour, for: now)?.start ?? now : Date(timeIntervalSince1970: 0)
        let start = hour.addingTimeInterval(-23 * 3600)
        let cutoff = now.addingTimeInterval(-24 * 3600)
        var total = 0.0
        var sampleCount = 0
        var burn = Array(repeating: 0.0, count: 24)
        var counts = Array(repeating: 0, count: 24)
        func bucket(for date: Date) -> Int? {
            let offset = date.timeIntervalSince(start) / 3600
            guard offset.isFinite && offset >= 0 && offset < 24 else { return nil }
            return Int(offset)
        }

        let selected = validNow ? selectedSeries(for: provider, accountID: accountID, preferredWindowIds: preferredWindowIds,
                                                  from: cutoff, to: now) : []
        for samples in selected {
            for sample in samples where sample.timestamp >= cutoff && sample.timestamp <= now {
                sampleCount += 1
                if let index = bucket(for: sample.timestamp) { counts[index] += 1 }
            }
            for (previous, current) in zip(samples, samples.dropFirst()) where current.timestamp >= cutoff && current.timestamp <= now {
                let interval = UsageInterval(previous, current)
                guard interval.delta > 0 else { continue }
                total += interval.seconds > 0
                    ? interval.delta * interval.overlap(from: cutoff, to: now) / interval.seconds : interval.delta
                guard let last = bucket(for: interval.end) else { continue }
                guard interval.seconds > 0 else {
                    burn[last] += interval.delta
                    continue
                }
                guard let first = bucket(for: max(interval.start, start)) else { continue }
                for index in first...last {
                    let lower = start.addingTimeInterval(Double(index) * 3600)
                    let overlap = interval.overlap(from: lower, to: lower.addingTimeInterval(3600))
                    burn[index] += interval.delta * overlap / interval.seconds
                }
            }
        }
        let buckets = (0..<24).map { index in
            HourlyBurnBucket(id: index, hourStart: start.addingTimeInterval(Double(index) * 3600),
                             burnPercent: burn[index], sampleCount: counts[index])
        }
        return ProviderUsageSummary(buckets: buckets, totalBurn24h: total,
                                    peakHourlyBurn: burn.max() ?? 0, recentSampleCount: sampleCount)
    }

    @discardableResult
    public func clearAnonymous(for provider: ProviderKind) -> Bool {
        let before = series.count
        series = series.filter { !($0.key.provider == provider && $0.key.accountID == nil) }
        guard series.count != before else { return false }
        scheduleWrite()
        return true
    }

    public func flush() { writer.flush() }

    private func scheduleWrite() {
        writer.schedule { [self] in
            if let data = try? JSONEncoder().encode(series.values.flatMap { $0 }) {
                defaults.set(data, forKey: key)
            }
        }
    }
}
