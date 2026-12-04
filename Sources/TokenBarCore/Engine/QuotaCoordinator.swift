import AppKit
import Foundation
import Observation

@MainActor @Observable public final class QuotaCoordinator {
    public let settings: AppSettings
    public private(set) var snapshots: [ProviderKind: ProviderSnapshot] = [:]
    public private(set) var lastUpdatedAt: Date?
    public private(set) var recentResetEvents: [ResetEvent] = []
    public private(set) var isRefreshing = false
    public private(set) var historyVersion = 0
    public var orderedSnapshots: [ProviderSnapshot] {
        ProviderKind.allCases.filter(settings.enabledProviders.contains).compactMap { snapshots[$0] }
    }
    public var recommendation: SmartRecommendation { SmartRecommendationEngine.recommend(from: orderedSnapshots) }

    @ObservationIgnored private var providers: [ProviderKind: any QuotaProvider]
    @ObservationIgnored private let usesDefaultProviders: Bool
    @ObservationIgnored private let detector: ResetDetector
    @ObservationIgnored private let historyStore: QuotaHistoryStore
    @ObservationIgnored private let notifications = NotificationManager()
    @ObservationIgnored private var inFlight: [ProviderKind: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var lastFetch: [ProviderKind: Date] = [:]
    @ObservationIgnored private var lowWindows: Set<String> = []
    @ObservationIgnored private var periodic: Task<Void, Never>?
    @ObservationIgnored private var resetWakeup: Task<Void, Never>?
    @ObservationIgnored private var attemptedResets: [ProviderKind: Date] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var runID: UUID?
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var geminiPath: String
    @ObservationIgnored private var antigravityPath: String

    public init(settings: AppSettings = AppSettings(), providers: [any QuotaProvider]? = nil,
                resetDetector: ResetDetector? = nil, historyStore: QuotaHistoryStore? = nil) {
        self.settings = settings
        self.detector = resetDetector ?? ResetDetector(defaults: settings.defaults)
        self.historyStore = historyStore ?? QuotaHistoryStore(defaults: settings.defaults)
        self.geminiPath = settings.customGeminiCredsPath
        self.antigravityPath = settings.customAntigravityCLIPath
        self.usesDefaultProviders = providers == nil
        let all = providers ?? [
            ChatGPTProvider(),
            AntigravityProvider(customCLIPath: settings.customAntigravityCLIPath),
            GeminiWebProvider(),
            GeminiLocalProvider(customPath: settings.customGeminiCredsPath)
        ]
        self.providers = Dictionary(all.map { ($0.kind, $0) }, uniquingKeysWith: { _, new in new })
    }

    public func start() {
        guard runID == nil else { return }
        let id = UUID()
        runID = id
        sleeping = false
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pause() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resume() }
            }
        ]
        observeSettings(id)
        schedulePeriodic()
        Task { [weak self] in
            guard let self, runID == id else { return }
            async let refreshed: Void = refreshAll(force: true)
            if settings.notifyOnReset || settings.notifyOnLowQuota { _ = await notifications.requestAuthorization() }
            await refreshed
        }
    }

    public func stop() {
        runID = nil
        pause()
        sleeping = false
        if !observers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            observers.forEach(center.removeObserver)
            observers.removeAll()
        }
    }

    public func refreshAll(force: Bool = false) async {
        guard !sleeping else { return }
        let tasks = ProviderKind.allCases.filter(settings.enabledProviders.contains).compactMap { kind -> Task<Void, Never>? in
            if let current = inFlight[kind] { return current.task }
            if !force, let last = lastFetch[kind], Date.now.timeIntervalSince(last) < 30 { return nil }
            return beginFetch(kind)
        }
        for task in tasks { await task.value }
    }

    public func refresh(provider: ProviderKind) async {
        if let task = beginFetch(provider) { await task.value }
    }

    public func popoverDidOpen() async { await refreshAll() }

    public func sendTestNotification() async {
        if await notifications.requestAuthorization() { await notifications.sendTestNotification() }
    }

    public func burnMetrics(for provider: ProviderKind, window: QuotaWindow, now: Date = .now) -> WindowBurnMetrics {
        _ = historyVersion
        return historyStore.burnMetrics(for: provider, window: window, now: now)
    }

    public func usageSummary(for provider: ProviderKind, now: Date = .now) -> ProviderUsageSummary {
        _ = historyVersion
        return historyStore.usageSummary(for: provider, now: now)
    }

    private func beginFetch(_ kind: ProviderKind) -> Task<Void, Never>? {
        guard !sleeping, settings.enabledProviders.contains(kind) else { return nil }
        syncCustomPaths()
        if let task = inFlight[kind]?.task { return task }
        guard let provider = providers[kind] else { return nil }
        let id = UUID()
        let task = Task { [weak self] in
            let snapshot = await provider.fetchSnapshot()
            guard let self, inFlight[kind]?.id == id else { return }
            if !Task.isCancelled, settings.enabledProviders.contains(kind), snapshot.provider == kind {
                lastFetch[kind] = .now
                await apply(snapshot)
            }
            if inFlight[kind]?.id == id { inFlight[kind] = nil }
            isRefreshing = !inFlight.isEmpty
        }
        inFlight[kind] = (id, task)
        isRefreshing = true
        return task
    }

    private func apply(_ snapshot: ProviderSnapshot) async {
        let kind = snapshot.provider
        if let previous = snapshots[kind], previous.accountLabel != snapshot.accountLabel {
            lowWindows = lowWindows.filter { !$0.hasPrefix(kind.rawValue + ".") }
        }
        snapshots[kind] = snapshot
        lastUpdatedAt = .now
        historyStore.record(snapshot: snapshot)
        historyVersion &+= 1
        let events = detector.detect(in: snapshot)
        recentResetEvents = Array((events + recentResetEvents).prefix(24))
        scheduleResetWakeup()
        if settings.notifyOnReset {
            for event in events where !Task.isCancelled { await notifications.sendResetNotification(for: event) }
        }
        guard snapshot.status == .connected, !snapshot.isEstimated else { return }
        for window in snapshot.windows where !Task.isCancelled {
            let key = kind.rawValue + "." + window.id
            if window.isLimitReached || window.remainingPercent <= settings.lowQuotaThresholdPercent {
                if settings.notifyOnLowQuota && lowWindows.insert(key).inserted {
                    await notifications.sendLowQuotaNotification(provider: kind, window: window)
                }
            } else { lowWindows.remove(key) }
        }
    }

    private func cancelFetch(_ kind: ProviderKind) {
        inFlight.removeValue(forKey: kind)?.task.cancel()
        isRefreshing = !inFlight.isEmpty
    }

    private func pause() {
        sleeping = true
        periodic?.cancel()
        resetWakeup?.cancel()
        for kind in Array(inFlight.keys) { cancelFetch(kind) }
    }

    private func resume() {
        guard runID != nil else { return }
        sleeping = false
        schedulePeriodic()
        Task { [weak self] in
            guard let self, runID != nil else { return }
            await refreshAll(force: true)
        }
    }

    private func syncCustomPaths() {
        guard usesDefaultProviders else { return }
        if geminiPath != settings.customGeminiCredsPath {
            geminiPath = settings.customGeminiCredsPath
            cancelFetch(.geminiLocal)
            snapshots[.geminiLocal] = nil
            lastFetch[.geminiLocal] = nil
            providers[.geminiLocal] = GeminiLocalProvider(customPath: geminiPath)
        }
        if antigravityPath != settings.customAntigravityCLIPath {
            antigravityPath = settings.customAntigravityCLIPath
            cancelFetch(.antigravity)
            snapshots[.antigravity] = nil
            lastFetch[.antigravity] = nil
            providers[.antigravity] = AntigravityProvider(customCLIPath: antigravityPath)
        }
    }

    private func observeSettings(_ id: UUID) {
        let old = withObservationTracking {
            (settings.enabledProviders, settings.refreshIntervalMinutes, settings.customGeminiCredsPath,
             settings.customAntigravityCLIPath, settings.notifyOnReset || settings.notifyOnLowQuota)
        } onChange: { [weak self] in
            Task { @MainActor in self?.settingsChanged(id) }
        }
        observedProviders = old.0
        observedInterval = old.1
        observedAlerts = old.4
    }

    @ObservationIgnored private var observedProviders: Set<ProviderKind> = []
    @ObservationIgnored private var observedInterval = 5
    @ObservationIgnored private var observedAlerts = false

    private func settingsChanged(_ id: UUID) {
        guard runID == id else { return }
        var added = settings.enabledProviders.subtracting(observedProviders)
        let removed = observedProviders.subtracting(settings.enabledProviders)
        let intervalChanged = observedInterval != settings.refreshIntervalMinutes
        let enableAlerts = !observedAlerts && (settings.notifyOnReset || settings.notifyOnLowQuota)
        if usesDefaultProviders && geminiPath != settings.customGeminiCredsPath {
            syncCustomPaths()
            added.insert(.geminiLocal)
        }
        if usesDefaultProviders && antigravityPath != settings.customAntigravityCLIPath {
            syncCustomPaths()
            added.insert(.antigravity)
        }
        for kind in removed {
            cancelFetch(kind)
            lastFetch[kind] = nil
            snapshots[kind] = nil
            attemptedResets[kind] = nil
        }
        observeSettings(id)
        if intervalChanged { schedulePeriodic() }
        scheduleResetWakeup()
        for kind in added { _ = beginFetch(kind) }
        if enableAlerts { Task { _ = await notifications.requestAuthorization() } }
    }

    private func schedulePeriodic() {
        periodic?.cancel()
        guard let id = runID, !sleeping else { return }
        let minutes = settings.refreshIntervalMinutes
        periodic = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(minutes * 60)) } catch { return }
                guard let self, runID == id else { return }
                await refreshAll(force: true)
            }
        }
    }

    private func scheduleResetWakeup() {
        resetWakeup?.cancel()
        guard let id = runID, !sleeping else { return }
        let dates = orderedSnapshots.flatMap { snapshot in
            snapshot.windows.compactMap { window -> (ProviderKind, Date)? in
                guard let reset = window.resetAt, reset.addingTimeInterval(10) > snapshot.fetchedAt,
                      reset > (attemptedResets[snapshot.provider] ?? .distantPast) else { return nil }
                return (snapshot.provider, reset)
            }
        }
        guard let first = dates.map(\.1).min() else { return }
        resetWakeup = Task { [weak self] in
            let delay = first.addingTimeInterval(10).timeIntervalSinceNow
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard !Task.isCancelled, let self, runID == id, !sleeping else { return }
            let cutoff = max(first, Date.now.addingTimeInterval(-10))
            var due: Set<ProviderKind> = []
            for (kind, date) in dates where date <= cutoff {
                attemptedResets[kind] = max(date, attemptedResets[kind] ?? .distantPast)
                due.insert(kind)
            }
            for kind in due {
                if let current = inFlight[kind] {
                    Task { [weak self] in
                        await current.task.value
                        guard let self, runID == id, !sleeping, !current.task.isCancelled else { return }
                        await refresh(provider: kind)
                    }
                } else { _ = beginFetch(kind) }
            }
            scheduleResetWakeup()
        }
    }
}
