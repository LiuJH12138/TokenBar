import CryptoKit
import Foundation

public enum ProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case chatgpt, antigravity, geminiWeb, geminiLocal
    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .chatgpt: "ChatGPT"
        case .antigravity: "Antigravity"
        case .geminiWeb: "Gemini 网页版"
        case .geminiLocal: "Gemini 本机"
        }
    }
}

public enum PaceStatus: String, Codable, Sendable {
    case comfortable, onTrack, burningFast, expiringUnused, exhausted, unknown
}

public enum ProviderAuthStatus: String, Codable, Sendable {
    case connected, needsAuth, degraded, error
}

public enum MenuBarDisplayStyle: String, CaseIterable, Codable, Sendable {
    case barsOnly, barsAndPercent, iconOnly
}

public enum HUDDockEdge: String, CaseIterable, Codable, Sendable {
    case left, right
}

public struct QuotaWindow: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let poolID: String?
    private let reportedUsage: Double?
    public var hasValidUsage: Bool { reportedUsage?.isFinite == true }
    // Keep the numeric API safe for existing views, which convert these values to Int.
    public var usedPercent: Double {
        guard let reportedUsage, reportedUsage.isFinite else { return 100 }
        return min(100, max(0, reportedUsage))
    }
    public var remainingPercent: Double { isLimitReached ? 0 : 100 - usedPercent }
    public var effectiveRemainingPercent: Double? { hasValidUsage || isLimitReached ? remainingPercent : nil }
    public var isDepleted: Bool { effectiveRemainingPercent == 0 }
    public let windowDurationSeconds: TimeInterval?
    public let resetAt: Date?
    public let resetTextFallback: String?
    public let isLimitReached: Bool

    private enum CodingKeys: String, CodingKey {
        case id, label, poolID, reportedUsage = "usedPercent", windowDurationSeconds, resetAt, resetTextFallback, isLimitReached
    }

    public init(id: String, label: String, usedPercent: Double, windowDurationSeconds: TimeInterval? = nil,
                resetAt: Date? = nil, resetTextFallback: String? = nil, isLimitReached: Bool = false,
                poolID: String? = nil) {
        self.id = id
        self.label = label
        self.poolID = poolID.flatMap { $0.isEmpty ? nil : $0 }
        self.reportedUsage = usedPercent.isFinite ? min(100, max(0, usedPercent)) : nil
        self.windowDurationSeconds = windowDurationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.resetAt = resetAt.flatMap { $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil }
        self.resetTextFallback = resetTextFallback
        self.isLimitReached = isLimitReached
    }

    public func timeRemainingFraction(now: Date = .now) -> Double? {
        guard let seconds = resetAt?.timeIntervalSince(now), seconds.isFinite,
              let duration = windowDurationSeconds, duration.isFinite, duration > 0 else { return nil }
        return min(1, max(0, seconds / duration))
    }

    public func paceStatus(now: Date = .now) -> PaceStatus {
        if isDepleted { return .exhausted }
        guard hasValidUsage, let seconds = resetAt?.timeIntervalSince(now), seconds.isFinite, seconds > 0 else { return .unknown }
        if seconds <= 7200 && remainingPercent >= 20 { return .expiringUnused }
        guard let fraction = timeRemainingFraction(now: now) else { return .unknown }
        let difference = remainingPercent - fraction * 100
        if difference > 15 { return .comfortable }
        if difference < -15 { return .burningFast }
        return .onTrack
    }

    public func formattedCountdown(now: Date = .now) -> String {
        guard let resetAt else { return resetTextFallback ?? "重置时间未知" }
        let seconds = resetAt.timeIntervalSince(now)
        guard seconds >= 60 else { return "即将重置" }
        let minutes = Int(min(seconds / 60, 525_960_000))
        let hours = minutes / 60
        let days = hours / 24
        if days > 0 { return "\(days)天" + (hours % 24 == 0 ? "" : " \(hours % 24)h") + " 后重置" }
        if hours > 0 { return "\(hours)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m") + " 后重置" }
        return "\(minutes)m 后重置"
    }

    public func formattedCompactCountdown(now: Date = .now) -> String {
        guard let resetAt else { return resetTextFallback ?? "—" }
        let seconds = resetAt.timeIntervalSince(now)
        guard seconds >= 60 else { return "<1m" }
        let minutes = Int(min(seconds / 60, 525_960_000))
        let hours = minutes / 60
        let days = hours / 24
        if days > 0 { return "\(days)d" + (hours % 24 == 0 ? "" : " \(hours % 24)h") }
        if hours > 0 { return "\(hours)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m") }
        return "\(minutes)m"
    }

    public func formattedResetClock(now: Date = .now, calendar: Calendar = .current) -> String? {
        guard let text = formattedCompactResetClock(now: now, calendar: calendar), let resetAt else { return nil }
        return calendar.isDate(resetAt, inSameDayAs: now) ? "今天 " + text : text
    }

    public func formattedCompactResetClock(now: Date = .now, calendar: Calendar = .current) -> String? {
        guard let resetAt, resetAt.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite,
              (Date.distantPast...Date.distantFuture).contains(resetAt) else { return nil }
        let style = Date.FormatStyle(locale: Locale(identifier: "zh_CN"), calendar: calendar, timeZone: calendar.timeZone)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return resetAt.formatted(calendar.isDate(resetAt, inSameDayAs: now) ? style : style.weekday(.abbreviated))
    }

    /// Older providers expose a model group through the label or bucket ID only.
    func resolvedPoolID(for provider: ProviderKind) -> String {
        if let poolID, !poolID.isEmpty { return poolID }
        return Self.fallbackPoolID(for: provider, id: id, label: label)
    }

    static func isChatBase(_ id: String) -> Bool { id == "primary" || id == "secondary" }

    static func fallbackPoolID(for provider: ProviderKind, id: String, label: String = "") -> String {
        switch provider {
        case .geminiLocal: return id
        case .antigravity:
            if let separator = label.range(of: " · ") { return String(label[..<separator.lowerBound]) }
            for suffix in ["-5h", "-five-hour", "-daily", "-24h", "-weekly", "-7d"] where id.hasSuffix(suffix) {
                return String(id.dropLast(suffix.count))
            }
            return id
        case .chatgpt, .geminiWeb: return "base"
        }
    }
}

struct QuotaSeriesKey: Codable, Hashable, Sendable {
    let provider: ProviderKind
    let accountID: String?
    let windowId: String
}

enum QuotaCycle {
    static func resetAdvanced(from previous: Date?, to current: Date?) -> Bool {
        guard let previous, let current else { return false }
        return current.timeIntervalSince(previous) > 600
    }

    static func recovered(from previous: Double, to current: Double) -> Bool {
        current >= 98 && current - previous >= 15
    }
}

public struct ModelAvailability: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let modelName: String
    public let available: Bool
    public let availableAt: Date?

    public init(id: String, modelName: String, available: Bool, availableAt: Date? = nil) {
        self.id = id
        self.modelName = modelName
        self.available = available
        self.availableAt = availableAt
    }
}

public struct ProviderSnapshot: Identifiable, Codable, Equatable, Sendable {
    public var id: ProviderKind { provider }
    public let provider: ProviderKind
    public let accountLabel: String?
    public let accountIdentifier: String?
    public let planTitle: String?
    public let status: ProviderAuthStatus
    public let statusMessage: String?
    public let sourceDescription: String
    public let windows: [QuotaWindow]
    public let modelStatuses: [ModelAvailability]
    public let fetchedAt: Date
    public let isEstimated: Bool
    public let creditBalance: String?

    public var accountID: String? { Self.accountID(for: accountIdentifier ?? accountLabel) }

    static func accountID(for label: String?) -> String? {
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        return SHA256.hash(data: Data(label.precomposedStringWithCanonicalMapping.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public init(provider: ProviderKind, accountLabel: String? = nil, accountIdentifier: String? = nil,
                planTitle: String? = nil,
                status: ProviderAuthStatus, statusMessage: String? = nil, sourceDescription: String,
                windows: [QuotaWindow] = [], modelStatuses: [ModelAvailability] = [],
                fetchedAt: Date = .now, isEstimated: Bool = false, creditBalance: String? = nil) {
        self.provider = provider
        self.accountLabel = accountLabel
        self.accountIdentifier = accountIdentifier.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        self.planTitle = planTitle
        self.status = status
        self.statusMessage = statusMessage
        self.sourceDescription = sourceDescription
        self.windows = windows
        self.modelStatuses = modelStatuses
        self.fetchedAt = fetchedAt
        self.isEstimated = isEstimated
        self.creditBalance = creditBalance
    }

    public var primaryWindow: QuotaWindow? {
        let baseWindows = provider == .chatgpt ? windows.filter { QuotaWindow.isChatBase($0.id) } : []
        return (baseWindows.isEmpty ? windows : baseWindows).filter { $0.effectiveRemainingPercent != nil }.min {
            ($0.remainingPercent, $0.id) < ($1.remainingPercent, $1.id)
        }
    }

    public var headlineRemainingPercent: Double? {
        primaryWindow?.effectiveRemainingPercent
    }

    /// True when at least one independent quota pool still has usable remaining quota.
    public var hasAnyAvailablePool: Bool {
        let baseWindows = provider == .chatgpt ? windows.filter { QuotaWindow.isChatBase($0.id) } : []
        let active = (baseWindows.isEmpty ? windows : baseWindows).filter { $0.effectiveRemainingPercent != nil }
        guard !active.isEmpty else { return false }
        let pools = Dictionary(grouping: active) { $0.resolvedPoolID(for: provider) }
        return pools.values.contains { pool in !pool.contains(where: \.isDepleted) }
    }
}

public struct SmartRecommendation: Sendable, Equatable {
    public let recommendedProvider: ProviderKind?
    public let headline: String
    public let reason: String
    public let rankedProviders: [ProviderKind]

    public init(recommendedProvider: ProviderKind?, headline: String, reason: String, rankedProviders: [ProviderKind]) {
        self.recommendedProvider = recommendedProvider
        self.headline = headline
        self.reason = reason
        self.rankedProviders = rankedProviders
    }
}

public struct ResetEvent: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let provider: ProviderKind
    public let windowId: String
    public let windowLabel: String
    public let previousRemainingPercent: Double
    public let currentRemainingPercent: Double
    public let detectedAt: Date

    public init(id: UUID = UUID(), provider: ProviderKind, windowId: String, windowLabel: String,
                previousRemainingPercent: Double, currentRemainingPercent: Double, detectedAt: Date = .now) {
        self.id = id
        self.provider = provider
        self.windowId = windowId
        self.windowLabel = windowLabel
        self.previousRemainingPercent = previousRemainingPercent
        self.currentRemainingPercent = currentRemainingPercent
        self.detectedAt = detectedAt
    }
}
