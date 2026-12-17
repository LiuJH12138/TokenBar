import AppKit
import SwiftUI
import TokenBarCore
import UserNotifications

@MainActor
final class TokenBarAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let coordinator = QuotaCoordinator()
    private let webLoginController = GeminiWebLoginWindowController()
    private let settingsController = SettingsWindowController()
    private lazy var hudController = FloatingHUDController(
        coordinator: coordinator,
        onOpenSettings: { [weak self] tab in self?.openSettings(tab) },
        onOpenWebLogin: { [weak self] in self?.openWebLogin() }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if Bundle.main.bundleURL.pathExtension == "app" {
            UNUserNotificationCenter.current().delegate = self
        }
        coordinator.start()
        hudController.syncVisibility()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // A floating panel or the invisible WebKit host can count as a visible window.
        if hasVisibleWindows, sender.windows.contains(where: {
            $0.isVisible && !$0.isMiniaturized && $0.styleMask.contains(.titled) && !($0 is NSPanel) && $0.alphaValue > 0
        }) {
            return true
        }
        hudController.syncVisibility()
        openSettings(.general)
        return false
    }

    func openSettings(_ tab: SettingsTab) {
        settingsController.show(coordinator: coordinator, initialTab: tab) { [weak self] in
            self?.openWebLogin()
        }
    }

    func openWebLogin() {
        settingsController.webLoginWillOpen()
        webLoginController.show { [weak self] in
            Task { await self?.coordinator.refreshAfterCredentialChange(provider: .geminiWeb) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

@main
struct TokenBarApp: App {
    @NSApplicationDelegateAdaptor(TokenBarAppDelegate.self) private var appDelegate

    var body: some Scene {
        let coordinator = appDelegate.coordinator
        let menuBarBinding = Binding<Bool>(
            get: { coordinator.settings.showMenuBarExtra },
            set: { coordinator.settings.showMenuBarExtra = $0 }
        )
        MenuBarExtra(isInserted: menuBarBinding) {
            PopoverContentView(
                coordinator: coordinator,
                onOpenWebLogin: appDelegate.openWebLogin,
                onOpenSettings: appDelegate.openSettings
            )
        } label: {
            MenuBarLabelView(coordinator: coordinator)
        }
        .menuBarExtraStyle(.window)
    }
}
