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
    private let reportedUsage: Double
    public var usedPercent: Double { min(100, max(0, reportedUsage)) }
    public var remainingPercent: Double { 100 - usedPercent }
    public let windowDurationSeconds: TimeInterval?
    public let resetAt: Date?
    public let resetTextFallback: String?
    public let isLimitReached: Bool

    private enum CodingKeys: String, CodingKey {
        case id, label, reportedUsage = "usedPercent", windowDurationSeconds, resetAt, resetTextFallback, isLimitReached
    }

    public init(id: String, label: String, usedPercent: Double, windowDurationSeconds: TimeInterval? = nil,
                resetAt: Date? = nil, resetTextFallback: String? = nil, isLimitReached: Bool = false) {
        self.id = id
        self.label = label
        self.reportedUsage = usedPercent.isFinite ? min(100, max(0, usedPercent)) : 0
        self.windowDurationSeconds = windowDurationSeconds
        self.resetAt = resetAt
        self.resetTextFallback = resetTextFallback
        self.isLimitReached = isLimitReached
    }

    public func timeRemainingFraction(now: Date = .now) -> Double? {
        guard let resetAt, let duration = windowDurationSeconds, duration > 0 else { return nil }
        return min(1, max(0, resetAt.timeIntervalSince(now) / duration))
    }

    public func paceStatus(now: Date = .now) -> PaceStatus {
        if isLimitReached || remainingPercent == 0 { return .exhausted }
        guard let seconds = resetAt?.timeIntervalSince(now), seconds > 0 else { return .unknown }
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

    public func formattedResetClock() -> String? {
        guard let resetAt else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(resetAt) {
            return "今天 " + resetAt.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        return resetAt.formatted(
            Date.FormatStyle(locale: Locale(identifier: "zh_CN"), calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.abbreviated)
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits)
        )
    }

    public func formattedCompactResetClock() -> String? {
        guard let resetAt else { return nil }
        let calendar = Calendar.current
        if calendar.isDateInToday(resetAt) {
            return resetAt.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        return resetAt.formatted(
            Date.FormatStyle(locale: Locale(identifier: "zh_CN"), calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.abbreviated)
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits)
        )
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
    public let planTitle: String?
    public let status: ProviderAuthStatus
    public let statusMessage: String?
    public let sourceDescription: String
    public let windows: [QuotaWindow]
    public let modelStatuses: [ModelAvailability]
    public let fetchedAt: Date
    public let isEstimated: Bool
    public let creditBalance: String?

    public init(provider: ProviderKind, accountLabel: String? = nil, planTitle: String? = nil,
                status: ProviderAuthStatus, statusMessage: String? = nil, sourceDescription: String,
                windows: [QuotaWindow] = [], modelStatuses: [ModelAvailability] = [],
                fetchedAt: Date = .now, isEstimated: Bool = false, creditBalance: String? = nil) {
        self.provider = provider
        self.accountLabel = accountLabel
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
        let baseWindows = provider == .chatgpt ? windows.filter { ["primary", "secondary"].contains($0.id) } : []
        return (baseWindows.isEmpty ? windows : baseWindows).min {
            ($0.isLimitReached ? 0 : $0.remainingPercent) < ($1.isLimitReached ? 0 : $1.remainingPercent)
        }
    }

    public var headlineRemainingPercent: Double? {
        primaryWindow.map { $0.isLimitReached ? 0 : $0.remainingPercent }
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
