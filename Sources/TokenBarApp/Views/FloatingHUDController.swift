import AppKit
import Observation
import SwiftUI
import TokenBarCore

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingHUDController: NSObject {
    private let coordinator: QuotaCoordinator
    private let hudState = FloatingHUDState()
    private let onOpenSettings: (SettingsTab) -> Void
    private let onOpenWebLogin: () -> Void

    private var hudPanel: HUDPanel?
    private var inspectorPanel: HUDPanel?
    private var collapseTask: Task<Void, Never>?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var keyMonitor: Any?

    private var dragStartOrigin: CGPoint?
    private var dragStartMouse: CGPoint?
    private var selectedRowIndex: Int = 0
    private var selectedRowCount: Int = 1

    /// Transparent panel stays at fixed generous width so SwiftUI drives 120fps expansion
    /// with zero AppKit/SwiftUI double-animation fighting; transparent pixels pass clicks through.
    private let panelWidth: CGFloat = 120
    private let collapsedVisualWidth: CGFloat = 52
    private let expandedVisualWidth: CGFloat = 104
    private let outerHorizontalPadding: CGFloat = 8

    init(
        coordinator: QuotaCoordinator,
        onOpenSettings: @escaping (SettingsTab) -> Void,
        onOpenWebLogin: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.onOpenSettings = onOpenSettings
        self.onOpenWebLogin = onOpenWebLogin
        super.init()
        observeSettings()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidFinishLaunching),
            name: NSApplication.didFinishLaunchingNotification,
            object: nil
        )
        Task { @MainActor [weak self] in
            self?.syncVisibility()
        }
    }

    @objc private func handleScreenChange() {
        repositionHUD(animated: false)
        repositionInspector(animated: false)
    }

    @objc private func handleDidFinishLaunching() {
        syncVisibility()
    }

    func syncVisibility() {
        if coordinator.settings.showFloatingHUD {
            showHUD()
        } else {
            hideHUD()
        }
    }

    func showHUD() {
        if hudPanel == nil {
            createHUDPanel()
        }
        repositionHUD(animated: false)
        hudPanel?.orderFrontRegardless()
    }

    func hideHUD() {
        closeInspector()
        hudPanel?.orderOut(nil)
    }

    private func createHUDPanel() {
        let content = FloatingHUDView(
            coordinator: coordinator,
            hudState: hudState,
            onHoverCapsule: { [weak self] hovering in
                self?.handleHover(hovering)
            },
            onSelectProvider: { [weak self] kind, index, total in
                self?.toggleInspector(for: kind, rowIndex: index, totalRows: total)
            },
            onDragChanged: { [weak self] mousePoint in
                self?.handleDragChanged(to: mousePoint)
            },
            onDragEnded: { [weak self] mousePoint in
                self?.handleDragEnded(at: mousePoint)
            },
            onRefreshAll: { [weak self] in
                guard let self else { return }
                Task { await self.coordinator.refreshAll(force: true) }
            },
            onOpenSettings: { [weak self] in
                self?.closeInspector()
                self?.onOpenSettings(.general)
            },
            onToggleEdge: { [weak self] in
                guard let self else { return }
                self.closeInspector()
                self.coordinator.settings.hudDockEdge = self.coordinator.settings.hudDockEdge == .left ? .right : .left
                self.repositionHUD(animated: true)
            },
            onToggleAlwaysShowPercent: { [weak self] in
                guard let self else { return }
                self.coordinator.settings.hudAlwaysShowPercent.toggle()
            },
            onHideHUD: { [weak self] in
                self?.coordinator.settings.showFloatingHUD = false
            }
        )

        let hosting = NSHostingView(rootView: content)
        let panel = HUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: computedHUDHeight()),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = hosting
        self.hudPanel = panel
    }

    private func handleHover(_ hovering: Bool) {
        collapseTask?.cancel()
        if hovering {
            hudState.isHovered = true
        } else {
            collapseTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self else { return }
                self.hudState.isHovered = false
                self.hudState.hoveredProvider = nil
            }
        }
    }

    private func handleDragChanged(to mousePoint: CGPoint) {
        guard let panel = hudPanel else { return }
        if dragStartOrigin == nil {
            closeInspector()
            hudState.isDragging = true
            dragStartOrigin = panel.frame.origin
            dragStartMouse = mousePoint
        }
        guard let startOrigin = dragStartOrigin, let startMouse = dragStartMouse else { return }
        let dx = mousePoint.x - startMouse.x
        let dy = mousePoint.y - startMouse.y
        var newOrigin = CGPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
        if let screen = screenContaining(point: mousePoint) ?? NSScreen.main {
            let visible = screen.visibleFrame
            newOrigin.y = min(visible.maxY - panel.frame.height - 4, max(visible.minY + 4, newOrigin.y))
        }
        panel.setFrameOrigin(newOrigin)
    }

    private func handleDragEnded(at mousePoint: CGPoint) {
        guard let panel = hudPanel else { return }
        dragStartOrigin = nil
        dragStartMouse = nil
        let screen = screenContaining(point: mousePoint) ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let visualCenterX: CGFloat = coordinator.settings.hudDockEdge == .left
                ? panel.frame.minX + outerHorizontalPadding + collapsedVisualWidth * 0.5
                : panel.frame.maxX - outerHorizontalPadding - collapsedVisualWidth * 0.5
            let newEdge: HUDDockEdge = visualCenterX > visible.midX ? .right : .left
            let usableHeight = max(1, visible.height - panel.frame.height - 8)
            let distanceFromTop = visible.maxY - 4 - panel.frame.maxY
            let ratio = min(0.92, max(0.08, Double(distanceFromTop / usableHeight)))
            coordinator.settings.hudDockEdge = newEdge
            coordinator.settings.hudVerticalRatio = ratio
        }
        Task { @MainActor [weak self] in
            self?.hudState.isDragging = false
            self?.repositionHUD(animated: true)
        }
    }

    // MARK: - Inspector Panel

    private func toggleInspector(for kind: ProviderKind, rowIndex: Int, totalRows: Int) {
        if hudState.selectedProvider == kind, inspectorPanel?.isVisible == true {
            closeInspector()
            return
        }
        hudState.selectedProvider = kind
        selectedRowIndex = rowIndex
        selectedRowCount = max(1, totalRows)
        showInspector(for: kind)
    }

    private func showInspector(for kind: ProviderKind) {
        let view = ProviderInspectorView(
            coordinator: coordinator,
            provider: kind,
            onRefresh: { [weak self] in
                guard let self else { return }
                Task { await self.coordinator.refresh(provider: kind) }
            },
            onOpenSettings: { [weak self] in
                self?.closeInspector()
                self?.onOpenSettings(.providers)
            },
            onOpenWebLogin: { [weak self] in
                self?.closeInspector()
                self?.onOpenWebLogin()
            }
        )

        let hosting = NSHostingView(rootView: view)
        let fitting = hosting.fittingSize
        let size = NSSize(width: max(400, fitting.width), height: max(206, fitting.height))

        let wasVisible = inspectorPanel?.isVisible == true
        if inspectorPanel == nil {
            let panel = HUDPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            inspectorPanel = panel
        }

        inspectorPanel?.contentView = hosting
        inspectorPanel?.setContentSize(size)
        repositionInspector(animated: wasVisible, force: true)
        if !wasVisible, let panel = inspectorPanel {
            let targetFrame = panel.frame
            let slideOffset: CGFloat = coordinator.settings.hudDockEdge == .left ? -8 : 8
            panel.setFrameOrigin(CGPoint(x: targetFrame.origin.x + slideOffset, y: targetFrame.origin.y))
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            inspectorPanel?.orderFrontRegardless()
        }
        installDismissMonitors()
        Task { await coordinator.popoverDidOpen() }
    }

    func closeInspector() {
        removeDismissMonitors()
        hudState.selectedProvider = nil
        guard let panel = inspectorPanel, panel.isVisible else {
            inspectorPanel?.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.hudState.selectedProvider == nil else { return }
                self.inspectorPanel?.orderOut(nil)
                self.inspectorPanel?.alphaValue = 1
            }
        })
    }

    private func resizeInspectorToFit() {
        guard let inspector = inspectorPanel, inspector.isVisible, let hosting = inspector.contentView else { return }
        let fitting = hosting.fittingSize
        let size = NSSize(width: max(400, fitting.width), height: max(206, fitting.height))
        if abs(inspector.frame.width - size.width) > 2 || abs(inspector.frame.height - size.height) > 2 {
            inspector.setContentSize(size)
            repositionInspector(animated: true)
        }
    }

    // MARK: - Layout Geometry

    private func computedHUDHeight() -> CGFloat {
        let count = max(1, coordinator.settings.enabledProviders.count)
        // Rows (40 each + 8 spacing) + capsule vertical padding (18) + outer padding (12)
        return CGFloat(count) * 40 + CGFloat(max(0, count - 1)) * 8 + 30
    }

    private func repositionHUD(animated: Bool) {
        guard let panel = hudPanel, !hudState.isDragging else { return }
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let height = computedHUDHeight()

        let x: CGFloat = coordinator.settings.hudDockEdge == .left
            ? visible.minX
            : visible.maxX - panelWidth

        let usableHeight = max(0, visible.height - height - 8)
        let y = visible.maxY - 4 - height - CGFloat(coordinator.settings.hudVerticalRatio) * usableHeight
        let target = NSRect(x: round(x), y: round(y), width: panelWidth, height: height)

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true)
        }
        repositionInspector(animated: animated)
    }

    private func repositionInspector(animated: Bool, force: Bool = false) {
        guard let hud = hudPanel, let inspector = inspectorPanel, (force || inspector.isVisible) else { return }
        guard let screen = hud.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = inspector.frame.size
        let gap: CGFloat = 4

        // Position directly adjacent to the expanded capsule visual edge
        let x: CGFloat = coordinator.settings.hudDockEdge == .left
            ? hud.frame.minX + outerHorizontalPadding + expandedVisualWidth + gap
            : hud.frame.maxX - outerHorizontalPadding - expandedVisualWidth - gap - size.width

        let rowFraction = CGFloat(selectedRowIndex) / CGFloat(max(1, selectedRowCount))
        let anchorY = hud.frame.maxY - rowFraction * hud.frame.height * 0.42
        var y = anchorY - size.height * 0.85
        y = min(visible.maxY - size.height - 6, max(visible.minY + 6, y))

        let clampedX = min(visible.maxX - size.width - 4, max(visible.minX + 4, x))
        let target = NSRect(x: round(clampedX), y: round(y), width: size.width, height: size.height)

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                inspector.animator().setFrame(target, display: true)
            }
        } else {
            inspector.setFrame(target, display: true)
        }
    }

    private func screenContaining(point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    // MARK: - Dismissal Monitors (outside click + Esc key)

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismissIfOutside(screenPoint: NSEvent.mouseLocation)
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self {
                let point = NSEvent.mouseLocation
                let inHUD = self.hudPanel?.frame.contains(point) == true
                let inInspector = self.inspectorPanel?.frame.contains(point) == true
                if !inHUD && !inInspector {
                    self.closeInspector()
                }
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.closeInspector()
                return nil
            }
            return event
        }
    }

    private func dismissIfOutside(screenPoint: CGPoint) {
        let inHUD = hudPanel?.frame.contains(screenPoint) == true
        let inInspector = inspectorPanel?.frame.contains(screenPoint) == true
        if !inHUD && !inInspector {
            closeInspector()
        }
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    // MARK: - Settings Observation

    private func observeSettings() {
        withObservationTracking {
            _ = coordinator.settings.showFloatingHUD
            _ = coordinator.settings.hudDockEdge
            _ = coordinator.settings.hudAlwaysShowPercent
            _ = coordinator.settings.enabledProviders
            _ = coordinator.snapshots
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncVisibility()
                if self.coordinator.settings.showFloatingHUD {
                    self.repositionHUD(animated: true)
                    if let selected = self.hudState.selectedProvider {
                        if !self.coordinator.settings.enabledProviders.contains(selected) {
                            self.closeInspector()
                        } else if self.inspectorPanel?.isVisible == true {
                            self.resizeInspectorToFit()
                        }
                    }
                }
                self.observeSettings()
            }
        }
    }
}
