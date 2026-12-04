import Foundation

@MainActor public final class ResetDetector {
    private struct Reading: Codable {
        let remaining: Double
        let reset: Date?
        let account: String?
        let fetchedAt: Date
        let lastNotifiedReset: Date?
    }

    private let defaults: UserDefaults
    private let key = "TokenBar.resetReadings.v1"
    private var readings: [String: Reading]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        readings = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Reading].self, from: $0) } ?? [:]
    }

    public func detect(in snapshot: ProviderSnapshot, now: Date = .now) -> [ResetEvent] {
        guard snapshot.status == .connected, !snapshot.isEstimated else { return [] }
        var events: [ResetEvent] = []
        for window in snapshot.windows {
            let id = snapshot.provider.rawValue + "." + window.id
            let current = window.isLimitReached ? 0 : window.remainingPercent
            let previous = readings[id].flatMap { $0.account == snapshot.accountLabel ? $0 : nil }
            if let previous, previous.fetchedAt > snapshot.fetchedAt { continue }
            var notified = previous?.lastNotifiedReset
            if let previous, previous.remaining < 95, current >= 98 {
                let elapsed = previous.reset.map { now.timeIntervalSince($0) >= -60 } ?? false
                let moved = window.resetAt.flatMap { reset in previous.reset.map { reset.timeIntervalSince($0) > 600 } } ?? false
                let duplicate = window.resetAt.flatMap { reset in notified.map { abs(reset.timeIntervalSince($0)) <= 60 } } ?? false
                if !duplicate && (current - previous.remaining >= 15 || elapsed || moved) {
                    events.append(ResetEvent(provider: snapshot.provider, windowId: window.id, windowLabel: window.label,
                                             previousRemainingPercent: previous.remaining, currentRemainingPercent: current, detectedAt: now))
                    notified = window.resetAt
                }
            }
            readings[id] = Reading(remaining: current, reset: window.resetAt, account: snapshot.accountLabel,
                                   fetchedAt: snapshot.fetchedAt, lastNotifiedReset: notified)
        }
        if !snapshot.windows.isEmpty, let data = try? JSONEncoder().encode(readings) { defaults.set(data, forKey: key) }
        return events
    }
}
