import Foundation
import UserNotifications

public struct NotificationManager: Sendable {
    public init() {}

    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return .current()
    }

    public func requestAuthorization() async -> Bool {
        guard let center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    public func sendResetNotification(for event: ResetEvent) async {
        let value = event.currentRemainingPercent.formatted(.number.precision(.fractionLength(0...1)))
        await send(id: event.id.uuidString, title: "\(event.provider.displayName) 额度已重置回满",
                   body: "\(event.windowLabel)已恢复至 \(value)%，现在可以放心使用。")
    }

    public func sendLowQuotaNotification(provider: ProviderKind, window: QuotaWindow) async {
        let value = window.isLimitReached ? "0" : window.remainingPercent.formatted(.number.precision(.fractionLength(0...1)))
        await send(id: "low.\(provider.rawValue).\(window.id)", title: "\(provider.displayName) 额度偏低",
                   body: "\(window.label)剩余 \(value)%，\(window.formattedCountdown())。")
    }

    public func sendTestNotification() async {
        await send(id: "TokenBar.test", title: "TokenBar 提醒已开启", body: "额度恢复或即将用完时，你会在这里收到提醒。")
    }

    private func send(id: String, title: String, body: String) async {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
