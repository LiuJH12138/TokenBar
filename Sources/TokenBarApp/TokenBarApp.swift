import AppKit
import SwiftUI
import TokenBarCore
import UserNotifications

@MainActor
final class TokenBarAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if Bundle.main.bundleURL.pathExtension == "app" {
            UNUserNotificationCenter.current().delegate = self
        }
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

    @State private var coordinator: QuotaCoordinator
    @State private var webLoginController: GeminiWebLoginWindowController
    @State private var settingsController: SettingsWindowController
    @State private var hudController: FloatingHUDController

    init() {
        let coord = QuotaCoordinator()
        coord.start()
        let webLogin = GeminiWebLoginWindowController()
        let settings = SettingsWindowController()
        let hud = FloatingHUDController(
            coordinator: coord,
            onOpenSettings: { tab in
                settings.show(coordinator: coord, initialTab: tab) {
                    webLogin.show {
                        Task { @MainActor in
                            await coord.refresh(provider: .geminiWeb)
                        }
                    }
                }
            },
            onOpenWebLogin: {
                webLogin.show {
                    Task { @MainActor in
                        await coord.refresh(provider: .geminiWeb)
                    }
                }
            }
        )
        _coordinator = State(initialValue: coord)
        _webLoginController = State(initialValue: webLogin)
        _settingsController = State(initialValue: settings)
        _hudController = State(initialValue: hud)
    }

    var body: some Scene {
        let menuBarBinding = Binding<Bool>(
            get: { coordinator.settings.showMenuBarExtra },
            set: { coordinator.settings.showMenuBarExtra = $0 }
        )
        MenuBarExtra(isInserted: menuBarBinding) {
            PopoverContentView(
                coordinator: coordinator,
                onOpenWebLogin: openWebLogin,
                onOpenSettings: { tab in openSettings(tab: tab) }
            )
        } label: {
            MenuBarLabelView(coordinator: coordinator)
        }
        .menuBarExtraStyle(.window)
    }

    private func openWebLogin() {
        webLoginController.show {
            Task { @MainActor in
                await coordinator.refresh(provider: .geminiWeb)
            }
        }
    }

    private func openSettings(tab: SettingsTab) {
        settingsController.show(coordinator: coordinator, initialTab: tab) {
            openWebLogin()
        }
    }
}
