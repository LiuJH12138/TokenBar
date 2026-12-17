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
    public var recommendation: SmartRecommendation {
        SmartRecommendationEngine.recommend(from: orderedSnapshots, now: now())
    }

    @ObservationIgnored private var providers: [ProviderKind: any QuotaProvider]
    @ObservationIgnored private let usesDefaultProviders: Bool
    @ObservationIgnored private let detector: ResetDetector
    @ObservationIgnored private let historyStore: QuotaHistoryStore
    @ObservationIgnored private let notifications: any NotificationClient
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let monotonicNow: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private let notificationCenter: NotificationCenter?
    @ObservationIgnored private var inFlight: [ProviderKind: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var lastFetch: [ProviderKind: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var activeAccounts: [ProviderKind: String] = [:]
    @ObservationIgnored private var lowWindows: Set<QuotaSeriesKey> = []
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var periodic: Task<Void, Never>?
    @ObservationIgnored private var resetWakeup: Task<Void, Never>?
    @ObservationIgnored private var resetStates: [ResetKey: ResetState] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var runID: UUID?
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var geminiPath: String
    @ObservationIgnored private var antigravityPath: String
    @ObservationIgnored private var observedProviders: Set<ProviderKind> = []
    @ObservationIgnored private var observedInterval = 5
    @ObservationIgnored private var observedAlerts = false

    public init(settings: AppSettings = AppSettings(), providers: [any QuotaProvider]? = nil,
                resetDetector: ResetDetector? = nil, historyStore: QuotaHistoryStore? = nil,
                notifications: any NotificationClient = NotificationManager(),
                now: @escaping @MainActor () -> Date = { .now },
                monotonicNow: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
                sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                notificationCenter: NotificationCenter? = nil) {
        self.settings = settings
        self.detector = resetDetector ?? ResetDetector(defaults: settings.defaults, now: now())
        self.historyStore = historyStore ?? QuotaHistoryStore(defaults: settings.defaults, now: now())
        self.notifications = notifications
        self.now = now
        self.monotonicNow = monotonicNow
        self.sleep = sleep
        self.notificationCenter = notificationCenter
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
        let center = notificationCenter ?? NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.runID == id { self?.pause() } }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.runID == id { self?.resume() } }
            }
        ]
        for kind in ProviderKind.allCases where !settings.enabledProviders.contains(kind) { clearSource(kind) }
        observeSettings(id)
        schedulePeriodic()
        startup = Task { [weak self] in
            guard let self, canFetch(run: id) else { return }
            _ = beginRefresh(settings.enabledProviders, force: true, run: id)
            if settings.notifyOnReset || settings.notifyOnLowQuota { _ = await notifications.requestAuthorization() }
        }
    }

    public func stop() {
        runID = nil
        pause()
        sleeping = false
        if !observers.isEmpty {
            let center = notificationCenter ?? NSWorkspace.shared.notificationCenter
            observers.forEach(center.removeObserver)
            observers.removeAll()
        }
    }

    public func refreshAll(force: Bool = false) async {
        let tasks = beginRefresh(settings.enabledProviders, force: force, run: nil)
        for task in tasks { await task.value }
    }

    public func refresh(provider: ProviderKind) async {
        let tasks = beginRefresh([provider], force: true, run: nil)
        for task in tasks { await task.value }
    }

    /// Cancels any in-flight request from a previous account/session, isolates anonymous history and reset state,
    /// and starts a fresh fetch for the updated credential or web session.
    public func refreshAfterCredentialChange(provider kind: ProviderKind) async {
        clearSource(kind)
        isolateAnonymousState(for: kind)
        scheduleResetWakeup()
        let tasks = beginRefresh([kind], force: true, run: nil)
        for task in tasks { await task.value }
    }

    public func popoverDidOpen() async { await refreshAll() }

    @discardableResult
    public func sendTestNotification() async -> NotificationDeliveryResult {
        await notifications.sendTestNotification()
    }

    public func burnMetrics(for provider: ProviderKind, window: QuotaWindow, now: Date? = nil) -> WindowBurnMetrics {
        _ = historyVersion
        return historyStore.burnMetrics(for: provider, window: window, accountID: activeAccounts[provider], now: now ?? self.now())
    }

    public func usageSummary(for provider: ProviderKind, now: Date? = nil) -> ProviderUsageSummary {
        _ = historyVersion
        return historyStore.usageSummary(for: provider, accountID: activeAccounts[provider], now: now ?? self.now())
    }

    // A nil run is reserved for manual requests, which are valid even before start().
    private func canFetch(run: UUID?) -> Bool {
        !Task.isCancelled && !sleeping && (run == nil || run == runID)
    }

    private func isCurrent(_ kind: ProviderKind, request: UUID, run: UUID?) -> Bool {
        guard canFetch(run: run), inFlight[kind]?.id == request, settings.enabledProviders.contains(kind) else { return false }
        // The observation callback can still be queued when a fetch returns.
        switch kind {
        case .geminiLocal: return geminiPath == settings.customGeminiCredsPath
        case .antigravity: return antigravityPath == settings.customAntigravityCLIPath
        case .chatgpt, .geminiWeb: return true
        }
    }

    private func beginRefresh(_ kinds: Set<ProviderKind>, force: Bool, run: UUID?) -> [Task<Void, Never>] {
        guard canFetch(run: run) else { return [] }
        let changed = syncCustomPaths()
        let requested = runID == nil ? kinds : kinds.union(changed)
        return ProviderKind.allCases.compactMap { kind in
            guard requested.contains(kind), settings.enabledProviders.contains(kind) else { return nil }
            if let current = inFlight[kind] { return current.task }
            if !force, let last = lastFetch[kind], last.duration(to: monotonicNow()) < .seconds(30) { return nil }
            return beginFetch(kind, run: run)
        }
    }

    private func beginFetch(_ kind: ProviderKind, run: UUID?) -> Task<Void, Never>? {
        guard canFetch(run: run), settings.enabledProviders.contains(kind), let provider = providers[kind] else { return nil }
        if let current = inFlight[kind] { return current.task }
        let id = UUID()
        let task = Task { [weak self] in
            var accepted: ProviderSnapshot?
            defer { self?.finishFetch(kind, request: id, snapshot: accepted) }
            guard self?.isCurrent(kind, request: id, run: run) == true else { return }
            self?.claimDueResets(for: kind)
            let snapshot = await provider.fetchSnapshot()
            guard let self, isCurrent(kind, request: id, run: run), snapshot.provider == kind else { return }
            if await apply(snapshot) { accepted = snapshot }
        }
        inFlight[kind] = (id, task)
        isRefreshing = true
        return task
    }

    private func finishFetch(_ kind: ProviderKind, request: UUID, snapshot: ProviderSnapshot?) {
        guard inFlight[kind]?.id == request else { return }
        inFlight[kind] = nil
        isRefreshing = !inFlight.isEmpty
        finishResets(for: kind, snapshot: snapshot)
        scheduleResetWakeup()
    }

    private func apply(_ snapshot: ProviderSnapshot) async -> Bool {
        let kind = snapshot.provider
        let time = now()
        let accountID = snapshot.accountID
        guard time.timeIntervalSinceReferenceDate.isFinite, snapshot.fetchedAt.timeIntervalSinceReferenceDate.isFinite,
              snapshot.fetchedAt <= time else { return false }
        if let previous = snapshots[kind], previous.fetchedAt <= time, snapshot.fetchedAt < previous.fetchedAt {
            let previousID = previous.status == .connected ? previous.accountID : activeAccounts[kind]
            if previousID == accountID || (accountID == nil && snapshot.status != .connected) { return false }
        }

        // A service error may omit the account label. Keep pending retries for the last connected account.
        if snapshot.status == .connected, activeAccounts[kind] != accountID {
            clearAlertsAndResets(kind)
            activeAccounts[kind] = accountID
        }
        lastFetch[kind] = monotonicNow()
        snapshots[kind] = snapshot
        lastUpdatedAt = time
        historyStore.record(snapshot: snapshot, now: time)
        historyVersion &+= 1
        guard snapshot.status == .connected, !snapshot.isEstimated else { return true }

        trackResets(in: snapshot)
        let events = detector.detect(in: snapshot, now: time, trackNotifications: settings.notifyOnReset)
        recentResetEvents = Array((events + recentResetEvents).prefix(24))
        if settings.notifyOnReset {
            for event in detector.pendingNotifications(in: snapshot) {
                guard !Task.isCancelled, settings.enabledProviders.contains(kind), settings.notifyOnReset else { break }
                let result = await notifications.sendResetNotification(for: event)
                if result == .delivered, !Task.isCancelled { detector.markDelivered(event, accountID: accountID, at: now()) }
            }
        }
        for window in snapshot.windows {
            guard !Task.isCancelled, settings.enabledProviders.contains(kind) else { break }
            guard let remaining = window.effectiveRemainingPercent else { continue }
            let key = QuotaSeriesKey(provider: kind, accountID: accountID, windowId: window.id)
            let threshold = settings.lowQuotaThresholdPercent
            if remaining <= threshold {
                guard settings.notifyOnLowQuota, !lowWindows.contains(key) else { continue }
                let result = await notifications.sendLowQuotaNotification(provider: kind, window: window)
                if result == .delivered, !Task.isCancelled { lowWindows.insert(key) }
            } else if remaining >= min(100, threshold + 5) {
                lowWindows.remove(key)
            }
        }
        return true
    }

    private func cancelFetch(_ kind: ProviderKind) {
        inFlight.removeValue(forKey: kind)?.task.cancel()
        isRefreshing = !inFlight.isEmpty
    }

    private func clearAlertsAndResets(_ kind: ProviderKind) {
        lowWindows = lowWindows.filter { $0.provider != kind }
        resetStates = resetStates.filter { $0.key.provider != kind }
    }

    private func clearSource(_ kind: ProviderKind) {
        cancelFetch(kind)
        clearAlertsAndResets(kind)
        activeAccounts[kind] = nil
        snapshots[kind] = nil
        lastFetch[kind] = nil
    }

    private func isolateAnonymousState(for kind: ProviderKind) {
        let clearedHistory = historyStore.clearAnonymous(for: kind)
        detector.clearAnonymous(for: kind)
        recentResetEvents.removeAll { $0.provider == kind }
        if clearedHistory { historyVersion &+= 1 }
    }

    private func pause() {
        sleeping = true
        startup?.cancel()
        wake?.cancel()
        periodic?.cancel()
        resetWakeup?.cancel()
        for kind in Array(inFlight.keys) { cancelFetch(kind) }
        for (key, state) in resetStates {
            if case .inFlight(let retries) = state { resetStates[key] = .pending(at: key.due, retries: retries) }
        }
        historyStore.flush()
        detector.flush()
    }

    private func resume() {
        guard let id = runID else { return }
        sleeping = false
        schedulePeriodic()
        wake?.cancel()
        wake = Task { [weak self] in
            guard let self, canFetch(run: id) else { return }
            _ = beginRefresh(settings.enabledProviders, force: true, run: id)
        }
    }

    private func syncCustomPaths() -> Set<ProviderKind> {
        var changed: Set<ProviderKind> = []
        if geminiPath != settings.customGeminiCredsPath {
            geminiPath = settings.customGeminiCredsPath
            changed.insert(.geminiLocal)
            if usesDefaultProviders { providers[.geminiLocal] = GeminiLocalProvider(customPath: geminiPath) }
        }
        if antigravityPath != settings.customAntigravityCLIPath {
            antigravityPath = settings.customAntigravityCLIPath
            changed.insert(.antigravity)
            if usesDefaultProviders { providers[.antigravity] = AntigravityProvider(customCLIPath: antigravityPath) }
        }
        for kind in changed {
            clearSource(kind)
            isolateAnonymousState(for: kind)
        }
        if !changed.isEmpty { scheduleResetWakeup() }
        return changed
    }

    private func observeSettings(_ id: UUID) {
        let old = withObservationTracking {
            (settings.enabledProviders, settings.refreshIntervalMinutes, settings.customGeminiCredsPath,
             settings.customAntigravityCLIPath, settings.notifyOnReset, settings.notifyOnLowQuota)
        } onChange: { [weak self] in
            Task { @MainActor in self?.settingsChanged(id) }
        }
        observedProviders = old.0
        observedInterval = old.1
        observedAlerts = old.4 || old.5
    }

    private func settingsChanged(_ id: UUID) {
        guard runID == id else { return }
        let added = settings.enabledProviders.subtracting(observedProviders).union(syncCustomPaths())
        let removed = observedProviders.subtracting(settings.enabledProviders)
        let intervalChanged = observedInterval != settings.refreshIntervalMinutes
        let enableAlerts = !observedAlerts && (settings.notifyOnReset || settings.notifyOnLowQuota)
        for kind in removed { clearSource(kind) }
        observeSettings(id)
        if intervalChanged { schedulePeriodic() }
        for kind in added { _ = beginFetch(kind, run: id) }
        scheduleResetWakeup()
        if enableAlerts {
            Task { [weak self] in
                guard let self, canFetch(run: id) else { return }
                _ = await notifications.requestAuthorization()
            }
        }
    }

    private func schedulePeriodic() {
        periodic?.cancel()
        guard let id = runID, !sleeping else { return }
        let interval = Duration.seconds(settings.refreshIntervalMinutes * 60)
        periodic = Task { [weak self, sleep] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard let self, canFetch(run: id) else { return }
                // Only manual refreshes wait for results. A slow provider must not set the polling cadence.
                _ = beginRefresh(settings.enabledProviders, force: true, run: id)
            }
        }
    }

    private struct ResetKey: Hashable {
        let provider: ProviderKind
        let reset: Date
        var due: Date { reset.addingTimeInterval(10) }
    }

    private enum ResetState {
        case pending(at: Date, retries: Int)
        case inFlight(retries: Int)
        case completed
        case exhausted
    }

    private func trackResets(in snapshot: ProviderSnapshot) {
        let dates = Set(snapshot.windows.compactMap(\.resetAt).filter { (Date.distantPast...Date.distantFuture).contains($0) })
        resetStates = resetStates.filter { key, state in
            if case .inFlight = state { return true }
            return key.provider != snapshot.provider || dates.contains(key.reset)
        }
        for date in dates {
            let key = ResetKey(provider: snapshot.provider, reset: date)
            if key.due > snapshot.fetchedAt && resetStates[key] == nil {
                resetStates[key] = .pending(at: key.due, retries: 0)
            }
        }
    }

    // Only requests actually started after the deadline may satisfy the reset. An earlier in-flight
    // request delays scheduling until it finishes, without consuming an attempt or spawning waiters.
    private func claimDueResets(for kind: ProviderKind) {
        let time = now()
        for (key, state) in resetStates where key.provider == kind && key.due <= time {
            if case .pending(let date, let retries) = state, date <= time {
                resetStates[key] = .inFlight(retries: retries)
            }
        }
    }

    private func finishResets(for kind: ProviderKind, snapshot: ProviderSnapshot?) {
        let backoff: [TimeInterval] = [5, 15]
        for (key, state) in resetStates where key.provider == kind {
            guard case .inFlight(let retries) = state else { continue }
            if let snapshot, snapshot.status == .connected, !snapshot.isEstimated, snapshot.fetchedAt >= key.due {
                resetStates[key] = .completed
            } else if retries < backoff.count {
                resetStates[key] = .pending(at: max(key.due, now().addingTimeInterval(backoff[retries])), retries: retries + 1)
            } else {
                resetStates[key] = .exhausted
            }
        }
    }

    private func scheduleResetWakeup() {
        resetWakeup?.cancel()
        guard let id = runID, !sleeping else { return }
        let deadlines = resetStates.compactMap { key, state -> Date? in
            guard case .pending(let date, _) = state, inFlight[key.provider] == nil,
                  settings.enabledProviders.contains(key.provider) else { return nil }
            return date
        }
        guard let first = deadlines.min() else { return }
        resetWakeup = Task { [weak self, sleep, now] in
            let delay = first.timeIntervalSince(now())
            guard delay.isFinite else { return }
            if delay > 0 {
                do { try await sleep(.seconds(min(delay, 86_400))) } catch { return }
            }
            guard let self, canFetch(run: id) else { return }
            resetWakeup = nil
            // Wall time may have moved backwards while the monotonic sleep was running.
            let time = now()
            var due: Set<ProviderKind> = []
            for (key, state) in resetStates where key.due <= time && inFlight[key.provider] == nil {
                if case .pending(let date, _) = state, date <= time { due.insert(key.provider) }
            }
            _ = beginRefresh(due, force: true, run: id)
            scheduleResetWakeup()
        }
    }
}
