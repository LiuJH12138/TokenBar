import Foundation

@MainActor public final class ResetDetector {
    private struct Reading: Codable {
        let key: QuotaSeriesKey
        let remaining: Double
        let reset: Date?
        let fetchedAt: Date
        var lastNotifiedReset: Date?
        var lastNotifiedAt: Date?
        var pending: ResetEvent?

        func isCurrent(at now: Date) -> Bool {
            let age = now.timeIntervalSince(fetchedAt)
            return (0...30 * 86_400).contains(age) && (0...100).contains(remaining)
        }
    }

    private struct LegacyReading: Decodable {
        let remaining: Double
        let reset: Date?
        let account: String?
        let fetchedAt: Date
        let lastNotifiedReset: Date?
    }

    private let defaults: any KeyValueStore
    private let writer = CoalescedWrite()
    private let key = "TokenBar.resetReadings.v2"
    private let legacyKey = "TokenBar.resetReadings.v1"
    private let cooldown: TimeInterval = 3600
    private var readings: [QuotaSeriesKey: Reading] = [:]
    private var removeLegacyOnWrite = false

    public init(defaults: any KeyValueStore = UserDefaults.standard, now: Date = .now) {
        self.defaults = defaults
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: key),
           let records = try? decoder.decode([StoredRecord<Reading>].self, from: data) {
            for reading in records.compactMap(\.value) where reading.isCurrent(at: now) {
                readings[reading.key] = reading
            }
            if defaults.object(forKey: legacyKey) != nil {
                defaults.removeObject(forKey: legacyKey)
            }
            if readings.count != records.count { scheduleWrite() }
        } else if let data = defaults.data(forKey: legacyKey),
                  let records = try? decoder.decode([String: StoredRecord<LegacyReading>].self, from: data) {
            for (id, record) in records {
                guard let old = record.value, let dot = id.firstIndex(of: "."),
                      let provider = ProviderKind(rawValue: String(id[..<dot])) else { continue }
                let key = QuotaSeriesKey(provider: provider, accountID: ProviderSnapshot.accountID(for: old.account),
                                         windowId: String(id[id.index(after: dot)...]))
                let reading = Reading(key: key, remaining: old.remaining, reset: old.reset, fetchedAt: old.fetchedAt,
                                      lastNotifiedReset: old.lastNotifiedReset)
                if reading.isCurrent(at: now) { readings[key] = reading }
            }
            removeLegacyOnWrite = true
            scheduleWrite()
        }
    }

    /// Return new transitions once for the activity feed. Delivery retries use the separate pending event.
    public func detect(in snapshot: ProviderSnapshot, now: Date = .now, trackNotifications: Bool = true) -> [ResetEvent] {
        guard snapshot.status == .connected, !snapshot.isEstimated, snapshot.fetchedAt <= now,
              snapshot.fetchedAt.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite else { return [] }
        let previousCount = readings.count
        readings = readings.filter { $0.value.isCurrent(at: now) }
        var changed = readings.count != previousCount
        var events: [ResetEvent] = []
        let accountID = snapshot.accountID
        for window in snapshot.windows {
            guard let current = window.effectiveRemainingPercent else { continue }
            let key = QuotaSeriesKey(provider: snapshot.provider, accountID: accountID, windowId: window.id)
            let previous = readings[key]
            if let previous, previous.fetchedAt > snapshot.fetchedAt { continue }
            var reading = Reading(key: key, remaining: current, reset: window.resetAt, fetchedAt: snapshot.fetchedAt,
                                  lastNotifiedReset: previous?.lastNotifiedReset, lastNotifiedAt: previous?.lastNotifiedAt)
            guard reading.isCurrent(at: now) else { continue }
            if let previous, current >= 98 {
                let elapsed = previous.reset.map { snapshot.fetchedAt.timeIntervalSince($0) >= -60 } ?? false
                let moved = QuotaCycle.resetAdvanced(from: previous.reset, to: window.resetAt)
                let recovered = QuotaCycle.recovered(from: previous.remaining, to: current)
                let duplicate: Bool
                if let reset = window.resetAt, let notified = previous.lastNotifiedReset {
                    duplicate = abs(reset.timeIntervalSince(notified)) <= 60
                } else {
                    duplicate = previous.lastNotifiedAt.map { (0..<cooldown).contains(now.timeIntervalSince($0)) } ?? false
                }
                if !duplicate && previous.remaining < 95 && (recovered || elapsed || moved) {
                    let event = ResetEvent(provider: snapshot.provider, windowId: window.id, windowLabel: window.label,
                                           previousRemainingPercent: previous.remaining, currentRemainingPercent: current,
                                           detectedAt: snapshot.fetchedAt)
                    events.append(event)
                    if trackNotifications { reading.pending = event }
                } else if trackNotifications, !duplicate, !moved, let pending = previous.pending,
                          now.timeIntervalSince(pending.detectedAt) < cooldown {
                    reading.pending = ResetEvent(id: pending.id, provider: snapshot.provider, windowId: window.id,
                                                 windowLabel: window.label, previousRemainingPercent: pending.previousRemainingPercent,
                                                 currentRemainingPercent: current, detectedAt: pending.detectedAt)
                }
            }
            readings[key] = reading
            changed = true
        }
        if changed { scheduleWrite() }
        return events
    }

    func pendingNotifications(in snapshot: ProviderSnapshot) -> [ResetEvent] {
        let accountID = snapshot.accountID
        return snapshot.windows.compactMap { window in
            let key = QuotaSeriesKey(provider: snapshot.provider, accountID: accountID, windowId: window.id)
            guard let reading = readings[key], reading.fetchedAt == snapshot.fetchedAt else { return nil }
            return reading.pending
        }
    }

    func markDelivered(_ event: ResetEvent, accountID: String?, at now: Date) {
        let key = QuotaSeriesKey(provider: event.provider, accountID: accountID, windowId: event.windowId)
        guard var reading = readings[key], reading.pending?.id == event.id else { return }
        reading.lastNotifiedAt = now
        reading.lastNotifiedReset = reading.reset
        reading.pending = nil
        readings[key] = reading
        scheduleWrite()
    }

    public func clearAnonymous(for provider: ProviderKind) {
        let before = readings.count
        readings = readings.filter { !($0.key.provider == provider && $0.key.accountID == nil) }
        if readings.count != before { scheduleWrite() }
    }

    public func flush() { writer.flush() }

    private func scheduleWrite() {
        writer.schedule { [self] in
            if let data = try? JSONEncoder().encode(Array(readings.values)) {
                defaults.set(data, forKey: key)
                if removeLegacyOnWrite {
                    defaults.removeObject(forKey: legacyKey)
                    removeLegacyOnWrite = false
                }
            }
        }
    }
}
