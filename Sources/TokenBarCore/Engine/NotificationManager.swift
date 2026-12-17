import Foundation
import UserNotifications

public enum NotificationDeliveryResult: Sendable, Equatable {
    /// The system accepted the request. Banner presentation still depends on macOS settings.
    case delivered
    case unauthorized
    case unsupportedEnvironment
    case failed(String)
}

public protocol NotificationClient: Sendable {
    func requestAuthorization() async -> Bool
    func sendResetNotification(for event: ResetEvent) async -> NotificationDeliveryResult
    func sendLowQuotaNotification(provider: ProviderKind, window: QuotaWindow) async -> NotificationDeliveryResult
    func sendTestNotification() async -> NotificationDeliveryResult
}

public struct NotificationManager: NotificationClient {
    public init() {}

    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return .current()
    }

    public func requestAuthorization() async -> Bool {
        guard let center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func resetContent(for event: ResetEvent) -> (title: String, body: String) {
        let value = event.currentRemainingPercent.formatted(.number.precision(.fractionLength(0...1)))
        let status = event.currentRemainingPercent >= 99.5 ? "已回满" : "已恢复至 \(value)%"
        return ("\(event.provider.displayName) 额度\(status)", "\(event.windowLabel)已重置，当前剩余 \(value)%。")
    }

    @discardableResult
    public func sendResetNotification(for event: ResetEvent) async -> NotificationDeliveryResult {
        let text = Self.resetContent(for: event)
        return await send(id: event.id.uuidString, title: text.title, body: text.body)
    }

    @discardableResult
    public func sendLowQuotaNotification(provider: ProviderKind, window: QuotaWindow) async -> NotificationDeliveryResult {
        let value = window.remainingPercent.formatted(.number.precision(.fractionLength(0...1)))
        return await send(id: "low.\(provider.rawValue).\(window.id)", title: "\(provider.displayName) 额度偏低",
                          body: "\(window.label)剩余 \(value)%，\(window.formattedCountdown())。")
    }

    @discardableResult
    public func sendTestNotification() async -> NotificationDeliveryResult {
        await send(id: "TokenBar.test", title: "TokenBar 提醒已开启",
                   body: "额度恢复或即将用完时，你会在这里收到提醒。", requestPermission: true)
    }

    private func send(id: String, title: String, body: String, requestPermission: Bool = false) async -> NotificationDeliveryResult {
        guard let center else { return .unsupportedEnvironment }
        do {
            if requestPermission {
                guard try await center.requestAuthorization(options: [.alert, .sound]) else { return .unauthorized }
            }
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return .unauthorized }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            try Task.checkCancellation()
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            return .delivered
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
