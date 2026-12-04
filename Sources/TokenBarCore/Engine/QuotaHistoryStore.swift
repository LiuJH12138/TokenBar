import Foundation

public struct QuotaSample: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let provider: ProviderKind
    public let windowId: String
    public let usedPercent: Double
    public let remainingPercent: Double
    public let resetAt: Date?

    public init(
        timestamp: Date,
        provider: ProviderKind,
        windowId: String,
        usedPercent: Double,
        remainingPercent: Double,
        resetAt: Date?
    ) {
        self.timestamp = timestamp
        self.provider = provider
        self.windowId = windowId
        self.usedPercent = usedPercent
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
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
        guard let rate = burnRatePerHour, rate.isFinite else { return nil }
        if rate < 0.05 { return "0%/h" }
        if rate >= 10 { return "\(Int(rate.rounded()))%/h" }
        return String(format: "%.1f%%/h", rate)
    }

    public func formattedProjection(window: QuotaWindow, now: Date = .now) -> String? {
        if window.isLimitReached || window.remainingPercent <= 0.1 {
            return "已耗尽"
        }
        if let hours = estimatedHoursUntilExhausted,
           let resetAt = window.resetAt,
           hours * 3600 < resetAt.timeIntervalSince(now),
           hours > 0 {
            if hours < 1 {
                let mins = max(1, Int((hours * 60).rounded()))
                return "约 \(mins)m 后耗尽"
            }
            return String(format: "约 %.1fh 后耗尽", hours)
        }
        if let projected = projectedRemainingAtReset {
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
    public let buckets: [HourlyBurnBucket]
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
    private let defaults: UserDefaults
    private let key = "TokenBar.quotaHistory.v1"
    private var samples: [QuotaSample]
    private let maxAgeSeconds: TimeInterval = 48 * 3600
    private let maxSamples = 2_000

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        samples = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([QuotaSample].self, from: $0) } ?? []
    }

    public func record(snapshot: ProviderSnapshot, now: Date = .now) {
        guard snapshot.status == .connected, !snapshot.isEstimated, !snapshot.windows.isEmpty else { return }
        let ts = snapshot.fetchedAt
        var changed = false

        for window in snapshot.windows {
            let remaining = window.isLimitReached ? 0 : window.remainingPercent
            let used = 100 - remaining
            if let last = samples.last(where: { $0.provider == snapshot.provider && $0.windowId == window.id }) {
                let tooClose = abs(ts.timeIntervalSince(last.timestamp)) < 50
                let unchanged = abs(last.usedPercent - used) < 0.05 && last.resetAt == window.resetAt
                if tooClose && unchanged { continue }
            }
            samples.append(QuotaSample(
                timestamp: ts,
                provider: snapshot.provider,
                windowId: window.id,
                usedPercent: used,
                remainingPercent: remaining,
                resetAt: window.resetAt
            ))
            changed = true
        }

        let cutoff = now.addingTimeInterval(-maxAgeSeconds)
        let beforePrune = samples.count
        samples.removeAll { $0.timestamp < cutoff }
        if samples.count > maxSamples {
            samples.removeFirst(samples.count - maxSamples)
        }
        if changed || samples.count != beforePrune {
            persist()
        }
    }

    public func burnMetrics(for provider: ProviderKind, window: QuotaWindow, now: Date = .now) -> WindowBurnMetrics {
        let series = samples
            .filter { $0.provider == provider && $0.windowId == window.id && $0.timestamp <= now.addingTimeInterval(5) }
            .sorted { $0.timestamp < $1.timestamp }

        // 1. Live burn rate from recent historical deltas within the active reset cycle (last 3 hours).
        let liveWindowCutoff = now.addingTimeInterval(-3 * 3600)
        var recentDeltaUsed: Double = 0
        var recentElapsedSeconds: TimeInterval = 0

        if series.count >= 2 {
            for idx in 1..<series.count {
                let prev = series[idx - 1]
                let curr = series[idx]
                guard curr.timestamp >= liveWindowCutoff else { continue }
                let dt = curr.timestamp.timeIntervalSince(prev.timestamp)
                guard dt > 10, dt < 4 * 3600 else { continue }
                // Skip across a reset boundary (usedPercent dropped sharply or resetAt shifted forward significantly).
                let resetShifted: Bool = {
                    guard let pReset = prev.resetAt, let cReset = curr.resetAt else { return false }
                    return cReset.timeIntervalSince(pReset) > 600
                }()
                if resetShifted || curr.usedPercent + 1.0 < prev.usedPercent {
                    recentDeltaUsed = 0
                    recentElapsedSeconds = 0
                    continue
                }
                let delta = max(0, curr.usedPercent - prev.usedPercent)
                recentDeltaUsed += delta
                recentElapsedSeconds += dt
            }
        }

        var rate: Double?
        var isWindowAverage = false

        if recentElapsedSeconds >= 180, recentDeltaUsed > 0.05 {
            rate = recentDeltaUsed / (recentElapsedSeconds / 3600.0)
            isWindowAverage = false
        } else if let duration = window.windowDurationSeconds,
                  let resetAt = window.resetAt,
                  duration > 0 {
            let remainingSec = resetAt.timeIntervalSince(now)
            let elapsedSec = duration - remainingSec
            if elapsedSec >= 300, elapsedSec <= duration, window.usedPercent > 0.2 {
                rate = window.usedPercent / (elapsedSec / 3600.0)
                isWindowAverage = true
            } else if recentElapsedSeconds >= 180 {
                rate = 0
                isWindowAverage = false
            }
        } else if recentElapsedSeconds >= 180 {
            rate = 0
            isWindowAverage = false
        }

        guard let burnRate = rate, burnRate.isFinite else {
            return WindowBurnMetrics()
        }

        let remaining = window.isLimitReached ? 0 : window.remainingPercent
        var projectedRemaining: Double?
        if let resetAt = window.resetAt {
            let hoursLeft = max(0, resetAt.timeIntervalSince(now) / 3600.0)
            projectedRemaining = min(100, max(0, remaining - burnRate * hoursLeft))
        }

        let hoursToZero: Double? = burnRate > 0.05 ? (remaining / burnRate) : nil

        return WindowBurnMetrics(
            burnRatePerHour: burnRate,
            projectedRemainingAtReset: projectedRemaining,
            estimatedHoursUntilExhausted: hoursToZero,
            isWindowAverage: isWindowAverage
        )
    }

    public func usageSummary(for provider: ProviderKind, preferredWindowIds: [String]? = nil, now: Date = .now) -> ProviderUsageSummary {
        let calendar = Calendar.current
        let currentHourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        let start24h = currentHourStart.addingTimeInterval(-23 * 3600)

        var hourlyBurn = Array(repeating: 0.0, count: 24)
        var hourlyCounts = Array(repeating: 0, count: 24)

        let providerSamples = samples
            .filter { $0.provider == provider && $0.timestamp >= start24h.addingTimeInterval(-3600) }
            .sorted { $0.timestamp < $1.timestamp }

        // Group by windowId; prefer short-term (5h/primary) windows when present to avoid double-counting overlapping 5h + 7d pools.
        let grouped = Dictionary(grouping: providerSamples, by: \.windowId)
        let candidateIds: [String]
        if let preferredWindowIds, !preferredWindowIds.isEmpty {
            candidateIds = preferredWindowIds.filter { grouped[$0] != nil }
        } else {
            let shortTerm = grouped.keys.filter { id in
                let lower = id.lowercased()
                return lower == "primary" || lower.contains("5h") || lower == "pro" || lower == "flash"
            }
            candidateIds = shortTerm.isEmpty ? Array(grouped.keys) : shortTerm
        }

        var recentSampleCount = 0
        for windowId in candidateIds {
            guard let series = grouped[windowId], !series.isEmpty else { continue }
            for sample in series where sample.timestamp >= start24h {
                let idx = Int(sample.timestamp.timeIntervalSince(start24h) / 3600.0)
                if (0..<24).contains(idx) {
                    hourlyCounts[idx] += 1
                    recentSampleCount += 1
                }
            }
            guard series.count >= 2 else { continue }
            for i in 1..<series.count {
                let prev = series[i - 1]
                let curr = series[i]
                guard curr.timestamp >= start24h else { continue }
                let resetShifted: Bool = {
                    guard let pReset = prev.resetAt, let cReset = curr.resetAt else { return false }
                    return cReset.timeIntervalSince(pReset) > 600
                }()
                if resetShifted || curr.usedPercent + 1.0 < prev.usedPercent { continue }
                let delta = max(0, curr.usedPercent - prev.usedPercent)
                guard delta > 0 else { continue }
                let idx = Int(curr.timestamp.timeIntervalSince(start24h) / 3600.0)
                if (0..<24).contains(idx) {
                    hourlyBurn[idx] += delta
                }
            }
        }

        let buckets = (0..<24).map { idx in
            HourlyBurnBucket(
                id: idx,
                hourStart: start24h.addingTimeInterval(TimeInterval(idx) * 3600),
                burnPercent: hourlyBurn[idx],
                sampleCount: hourlyCounts[idx]
            )
        }
        let total = hourlyBurn.reduce(0, +)
        let peak = hourlyBurn.max() ?? 0
        return ProviderUsageSummary(
            buckets: buckets,
            totalBurn24h: total,
            peakHourlyBurn: peak,
            recentSampleCount: recentSampleCount
        )
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(samples) {
            defaults.set(data, forKey: key)
        }
    }
}
