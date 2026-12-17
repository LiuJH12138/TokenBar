import AppKit
import Observation
import SwiftUI
import TokenBarCore

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    convenience init(size: NSSize) {
        self.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                  backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }
}

@MainActor
final class FloatingHUDController: NSObject {
    private let coordinator: QuotaCoordinator
    private let hudState = FloatingHUDState()
    private let onOpenSettings: (SettingsTab) -> Void
    private let onOpenWebLogin: () -> Void

    private var hudPanel: HUDPanel?
    private var inspectorPanel: HUDPanel?
    private static let inspectorWidth: CGFloat = 396
    private var inspectorGeneration: UInt64 = 0
    private var collapseTask: Task<Void, Never>?
    private var globalClickMonitor: Any?
    private var localMonitor: Any?
    private var dragStart: (origin: CGPoint, mouse: CGPoint, screen: NSScreen?)?

    private struct Placement: Equatable {
        let edge: HUDDockEdge
        let ratio: Double
        let providers: [ProviderKind]
    }

    private var lastPlacement: Placement?
    private var placement: Placement {
        let settings = coordinator.settings
        return Placement(edge: settings.hudDockEdge, ratio: settings.hudVerticalRatio,
                         providers: ProviderKind.allCases.filter(settings.enabledProviders.contains))
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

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
    }

    @objc private func handleScreenChange() {
        endDragIfNeeded()
        guard hudPanel?.isVisible == true else { return }
        repositionHUD(animated: false, remeasureInspector: true)
    }

    func syncVisibility() {
        guard coordinator.settings.showFloatingHUD else {
            endDragIfNeeded()
            collapseTask?.cancel()
            hudState.isHovered = false
            hudState.hoveredProvider = nil
            closeInspector(animated: false)
            if hudPanel?.isVisible == true { hudPanel?.orderOut(nil) }
            return
        }

        if let selected = hudState.selectedProvider, !coordinator.settings.enabledProviders.contains(selected) {
            closeInspector()
        }
        if hudPanel == nil { createHUDPanel() }
        guard let panel = hudPanel else { return }
        if !panel.isVisible {
            repositionHUD(animated: false)
            panel.orderFrontRegardless()
        } else if lastPlacement != placement {
            repositionHUD(animated: true)
        }
    }

    private func createHUDPanel() {
        let content = FloatingHUDView(
            coordinator: coordinator,
            hudState: hudState,
            onHoverCapsule: { [weak self] hovering in self?.handleHover(hovering) },
            onSelectProvider: { [weak self] kind in self?.toggleInspector(for: kind) },
            onDragChanged: { [weak self] point in self?.handleDragChanged(to: point) },
            onDragEnded: { [weak self] point in self?.handleDragEnded(at: point) },
            onRefreshAll: { [weak self] in
                guard let self else { return }
                Task { await self.coordinator.refreshAll(force: true) }
            },
            onOpenSettings: { [weak self] tab in
                self?.closeInspector()
                self?.onOpenSettings(tab)
            },
            onToggleEdge: { [weak self] in
                guard let self else { return }
                self.closeInspector()
                let settings = self.coordinator.settings
                settings.hudDockEdge = settings.hudDockEdge == .left ? .right : .left
            },
            onToggleAlwaysShowPercent: { [weak self] in
                self?.coordinator.settings.hudAlwaysShowPercent.toggle()
            },
            onHideHUD: { [weak self] in
                self?.coordinator.settings.showFloatingHUD = false
            }
        )

        // The capsule expands within a fixed transparent panel; SwiftUI owns that animation.
        let hosting = NSHostingView(rootView: content)
        hosting.sizingOptions = []
        let panel = HUDPanel(size: NSSize(width: HUDLayout.panelWidth, height: HUDLayout.height(rows: placement.providers.count)))
        panel.contentView = hosting
        hudPanel = panel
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
        guard let panel = hudPanel, panel.isVisible, coordinator.settings.showFloatingHUD else { return }
        if dragStart == nil {
            closeInspector()
            hudState.isDragging = true
            dragStart = (panel.frame.origin, mousePoint, panel.screen)
        }
        guard let start = dragStart else { return }
        var origin = CGPoint(x: start.origin.x + mousePoint.x - start.mouse.x,
                             y: start.origin.y + mousePoint.y - start.mouse.y)
        if let visible = (screenContaining(point: mousePoint) ?? panel.screen)?.visibleFrame {
            origin.y = min(visible.maxY - panel.frame.height - 4, max(visible.minY + 4, origin.y))
        }
        panel.setFrameOrigin(origin)
    }

    private func endDragIfNeeded() {
        dragStart = nil
        hudState.isDragging = false
    }

    private func handleDragEnded(at mousePoint: CGPoint?) {
        guard let start = dragStart, let panel = hudPanel else { return }
        endDragIfNeeded()
        guard let mousePoint, let screen = screenContaining(point: mousePoint) ?? panel.screen ?? NSScreen.main else {
            repositionHUD(on: start.screen, animated: false)
            return
        }

        let visible = screen.visibleFrame
        let usableHeight = max(1, visible.height - panel.frame.height - 8)
        let distanceFromTop = visible.maxY - 4 - panel.frame.maxY
        coordinator.settings.hudDockEdge = mousePoint.x > visible.midX ? .right : .left
        coordinator.settings.hudVerticalRatio = Double(distanceFromTop / usableHeight)
        // The pointer can be on the next display while AppKit still assigns the panel to the old one.
        repositionHUD(on: screen, animated: true)
    }

    // MARK: - Inspector

    private func toggleInspector(for kind: ProviderKind) {
        guard coordinator.settings.enabledProviders.contains(kind) else { return }
        if hudState.selectedProvider == kind, inspectorPanel?.isVisible == true {
            closeInspector()
        } else {
            showInspector(for: kind)
        }
    }

    private func showInspector(for kind: ProviderKind) {
        guard let hud = hudPanel, let screen = hud.screen ?? NSScreen.main else { return }
        inspectorGeneration &+= 1
        let generation = inspectorGeneration
        hudState.selectedProvider = kind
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
            },
            onContentSizeChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.inspectorGeneration == generation,
                          let hud = self.hudPanel, let screen = hud.screen ?? NSScreen.main else { return }
                    self.repositionInspector(on: screen, hudFrame: hud.frame, remeasure: true, animated: false)
                }
            }
        )

        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = []
        let panel = inspectorPanel ?? HUDPanel(size: NSSize(width: Self.inspectorWidth, height: 260))
        inspectorPanel = panel
        let wasVisible = panel.isVisible
        // Replace a pending fade even when the panel has not yet been ordered out.
        panel.alphaValue = 1
        // NSWindow adopts a replacement controller's initial size, which otherwise starts at zero.
        hosting.view.setFrameSize(panel.frame.size)
        panel.contentViewController = hosting
        repositionInspector(on: screen, hudFrame: hud.frame, remeasure: true, animated: wasVisible)
        if !wasVisible {
            if reduceMotion {
                panel.orderFrontRegardless()
            } else {
                let target = panel.frame
                let offset: CGFloat = coordinator.settings.hudDockEdge == .left ? -8 : 8
                panel.setFrameOrigin(CGPoint(x: target.minX + offset, y: target.minY))
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.20
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
                    panel.animator().alphaValue = 1
                    panel.animator().setFrame(target, display: true)
                }
            }
        }
        installDismissMonitors()
        Task { await coordinator.popoverDidOpen() }
    }

    private func closeInspector(animated: Bool = true) {
        guard hudState.selectedProvider != nil || !animated else { return }
        inspectorGeneration &+= 1
        let generation = inspectorGeneration
        hudState.selectedProvider = nil
        guard let panel = inspectorPanel, panel.isVisible, animated, !reduceMotion else {
            finishClosingInspector(generation: generation)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in self?.finishClosingInspector(generation: generation) }
        })
    }

    private func finishClosingInspector(generation: UInt64) {
        guard generation == inspectorGeneration, hudState.selectedProvider == nil else { return }
        inspectorPanel?.orderOut(nil)
        inspectorPanel?.alphaValue = 1
        inspectorPanel?.contentViewController = nil
        removeDismissMonitors()
    }

    // MARK: - Geometry

    private func repositionHUD(on targetScreen: NSScreen? = nil, animated: Bool, remeasureInspector: Bool = false) {
        guard let panel = hudPanel, !hudState.isDragging,
              let screen = targetScreen ?? panel.screen ?? NSScreen.main else { return }
        let layout = placement
        lastPlacement = layout
        let visible = screen.visibleFrame
        let height = HUDLayout.height(rows: layout.providers.count)
        let x = layout.edge == .left ? visible.minX : visible.maxX - HUDLayout.panelWidth
        let usableHeight = max(0, visible.height - height - 8)
        let y = visible.maxY - 4 - height - CGFloat(layout.ratio) * usableHeight
        let target = NSRect(x: round(x), y: round(y), width: HUDLayout.panelWidth, height: height)
        move(panel, to: target, animated: animated)
        repositionInspector(on: screen, hudFrame: target, remeasure: remeasureInspector, animated: animated)
    }

    private func repositionInspector(on screen: NSScreen, hudFrame: NSRect, remeasure: Bool, animated: Bool) {
        guard let panel = inspectorPanel, let kind = hudState.selectedProvider,
              let row = placement.providers.firstIndex(of: kind),
              let hosting = panel.contentViewController as? NSHostingController<ProviderInspectorView> else { return }

        let bounds = screen.visibleFrame.insetBy(dx: 4, dy: 6)
        let width = min(Self.inspectorWidth, bounds.width)
        let height: CGFloat
        if remeasure {
            let fitting = hosting.sizeThatFits(in: NSSize(width: width, height: bounds.height))
            height = min(bounds.height, max(220, ceil(fitting.height)))
        } else {
            height = min(bounds.height, panel.frame.height)
        }

        let offset = HUDLayout.horizontalInset + HUDLayout.expandedWidth + 4
        let x = coordinator.settings.hudDockEdge == .left ? hudFrame.minX + offset : hudFrame.maxX - offset - width
        let anchorY = hudFrame.maxY - HUDLayout.rowCenter(fromTop: row)
        let target = NSRect(x: min(bounds.maxX - width, max(bounds.minX, round(x))),
                            y: min(bounds.maxY - height, max(bounds.minY, round(anchorY + 52 - height))),
                            width: width, height: height)
        move(panel, to: target, animated: animated)
    }

    private func move(_ panel: HUDPanel, to target: NSRect, animated: Bool) {
        guard panel.frame != target else { return }
        if animated && !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.20
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true)
        }
    }

    private func screenContaining(point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    // MARK: - Dismissal

    private func installDismissMonitors() {
        guard localMonitor == nil else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            self?.dismissIfOutside(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self, self.hudState.selectedProvider != nil else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53, let window = event.window ?? NSApp.keyWindow,
                      window === self.inspectorPanel || window === self.hudPanel else { return event }
                self.closeInspector()
                return nil
            }
            self.dismissIfOutside(event)
            return event
        }
    }

    private func dismissIfOutside(_ event: NSEvent) {
        guard hudState.selectedProvider != nil else { return }
        if let window = event.window {
            if (window === hudPanel || window === inspectorPanel),
               window.frame.contains(window.convertPoint(toScreen: event.locationInWindow)) { return }
        } else {
            // Without an associated window the event already carries screen coordinates.
            let point = event.locationInWindow
            if hudPanel?.frame.contains(point) == true || inspectorPanel?.frame.contains(point) == true { return }
        }
        closeInspector()
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func observeSettings() {
        // Data and hover/expansion are SwiftUI-only. Neither changes the panel footprint.
        withObservationTracking {
            _ = coordinator.settings.showFloatingHUD
            _ = placement
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeSettings()
                self?.syncVisibility()
            }
        }
    }
}
