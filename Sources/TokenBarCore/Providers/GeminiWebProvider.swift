import AppKit
import Foundation
import OSLog
import WebKit

public struct GeminiWebProvider: QuotaProvider {
    public let kind = ProviderKind.geminiWeb
    public init() {}
    public func fetchSnapshot() async -> ProviderSnapshot {
        await GeminiWebFetcher.shared.fetchSnapshot()
    }
}

enum WebFailure: Error {
    case network, cancelled, terminated, permanent, timeout

    var snapshot: ProviderSnapshot {
        let message: String = switch self {
        case .network: "无法访问 Gemini 用量页，请检查网络或代理后刷新。"
        case .cancelled: "刷新已取消。"
        case .terminated: "Gemini 网页进程已退出，请重新刷新。"
        case .permanent: "无法加载 Gemini 用量页，请检查登录状态与页面权限。"
        case .timeout: "Gemini 用量页加载超时，请稍后刷新。"
        }
        return ProviderSnapshot(provider: .geminiWeb, status: .error, statusMessage: message,
                                sourceDescription: "gemini.google.com/usage")
    }
}

typealias WebReadResult = Result<ProviderSnapshot, WebFailure>

@MainActor protocol GeminiWebSession: AnyObject {
    func read() async -> WebReadResult
    func reset()
    func clearData() async
}

@MainActor public final class GeminiWebFetcher {
    public static let shared = GeminiWebFetcher()
    public static let webDataStore = WKWebsiteDataStore.default()
    public static let usageURL = URL(string: "https://gemini.google.com/usage")!
    public static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private let session: any GeminiWebSession
    private let retryDelay: Duration
    private var generation: UInt64 = 0
    private var lastConnected: (generation: UInt64, snapshot: ProviderSnapshot)?
    private var clearing: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    private var waiters: [UUID: CheckedContinuation<ProviderSnapshot, Never>] = [:]

    public convenience init() {
        self.init(session: WebKitSession(), retryDelay: .milliseconds(800))
    }

    init(session: any GeminiWebSession, retryDelay: Duration) {
        self.session = session
        self.retryDelay = retryDelay
    }

    fileprivate static var signedOut: ProviderSnapshot {
        ProviderSnapshot(provider: .geminiWeb, status: .needsAuth,
                         statusMessage: "请在设置中登录 Google，再同步 Gemini 网页额度。", sourceDescription: "gemini.google.com/usage")
    }

    public func clearWebSession() async {
        if let clearing { await clearing.value; return }
        invalidate(sessionResult: Self.signedOut)
        let task = Task { await session.clearData() }
        clearing = task
        await task.value
        clearing = nil
    }

    public func fetchSnapshot() async -> ProviderSnapshot {
        guard !Task.isCancelled else { return WebFailure.cancelled.snapshot }
        guard clearing == nil else { return Self.signedOut }
        let caller = UUID()
        let epoch = generation
        let snapshot = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters[caller] = continuation
                if refresh == nil {
                    refresh = Task { await self.load(generation: epoch) }
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(caller) }
        }
        if Task.isCancelled { return WebFailure.cancelled.snapshot }
        if epoch != generation && snapshot.status != .needsAuth { return Self.signedOut }
        return snapshot
    }

    private func cancel(_ caller: UUID) {
        guard let waiter = waiters.removeValue(forKey: caller) else { return }
        if waiters.isEmpty {
            refresh?.cancel()
            refresh = nil
            session.reset()
        }
        waiter.resume(returning: WebFailure.cancelled.snapshot)
    }

    private func invalidate(sessionResult: ProviderSnapshot) {
        generation &+= 1
        lastConnected = nil
        refresh?.cancel()
        session.reset()
        complete(sessionResult)
    }

    private func complete(_ snapshot: ProviderSnapshot) {
        refresh = nil
        let continuations = waiters.values
        waiters.removeAll()
        for continuation in continuations { continuation.resume(returning: snapshot) }
    }

    private func load(generation epoch: UInt64) async {
        for attempt in 0...1 {
            guard !Task.isCancelled, generation == epoch else { return }
            let result = await session.read()
            guard !Task.isCancelled, generation == epoch else { return }
            switch result {
            case .success(let page):
                if page.status == .needsAuth { invalidate(sessionResult: page); return }
                if page.status == .connected { lastConnected = (epoch, page) }
                complete(page)
            case .failure(let failure):
                if failure == .terminated { session.reset() }
                if attempt == 0 && (failure == .network || failure == .terminated) {
                    do { try await Task.sleep(for: retryDelay) }
                    catch { return }
                    continue
                }
                if failure == .network, let cache = lastConnected, cache.generation == epoch,
                   (0..<1_800).contains(Date.now.timeIntervalSince(cache.snapshot.fetchedAt)) {
                    let old = cache.snapshot
                    complete(ProviderSnapshot(provider: .geminiWeb, accountLabel: old.accountLabel, planTitle: old.planTitle,
                        status: .degraded, statusMessage: "网络暂时不可用，显示本次会话的历史缓存。",
                        sourceDescription: old.sourceDescription + "（缓存）", windows: old.windows,
                        modelStatuses: old.modelStatuses, fetchedAt: old.fetchedAt, isEstimated: true, creditBalance: old.creditBalance))
                } else {
                    complete(failure.snapshot)
                }
            }
            return
        }
    }
}

@MainActor private final class WebKitSession: GeminiWebSession {
    private var hostWindow: NSWindow?
    private var sharedWebView: WKWebView?
    private var current: PageRead?

    func read() async -> WebReadResult {
        let reader = PageRead(webView: ensureWarmWebView())
        current = reader
        defer { if current === reader { current = nil } }
        return await reader.run()
    }

    func reset() {
        current?.finish(.failure(.cancelled))
        current = nil
        sharedWebView?.stopLoading()
        sharedWebView = nil
        hostWindow?.contentView = nil
        hostWindow?.close()
        hostWindow = nil
    }

    func clearData() async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let store = GeminiWebFetcher.webDataStore
        let records = await store.dataRecords(ofTypes: types)
        let google = records.filter { $0.displayName == "google.com" || $0.displayName.hasSuffix(".google.com") }
        await store.removeData(ofTypes: types, for: google)
    }

    private func ensureWarmWebView() -> WKWebView {
        if let existing = sharedWebView {
            return existing
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = GeminiWebFetcher.webDataStore
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        webView.customUserAgent = GeminiWebFetcher.safariUserAgent

        // Attach to a tiny invisible offscreen window so macOS WebKit doesn't aggressively throttle timers/SPA rendering.
        let win = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 1024, height: 768),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.contentView = webView
        win.orderBack(nil)
        self.hostWindow = win
        self.sharedWebView = webView
        return webView
    }

    @MainActor private final class PageRead: NSObject, WKNavigationDelegate {
        private static let logger = Logger(subsystem: "com.tokenbar.app", category: "GeminiWeb")
        private let webView: WKWebView
        private var state = WebNavigationState()
        private var continuation: CheckedContinuation<WebReadResult, Never>?
        private var poll: Task<Void, Never>?
        private var timeout: Task<Void, Never>?
        private var latest: ProviderSnapshot?

        init(webView: WKWebView) { self.webView = webView }

        func run() async -> WebReadResult {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    self.continuation = continuation
                    guard !Task.isCancelled else { finish(.failure(.cancelled)); return }
                    webView.navigationDelegate = self
                    let request = URLRequest(url: GeminiWebFetcher.usageURL, cachePolicy: .reloadIgnoringLocalCacheData,
                                             timeoutInterval: 20)
                    guard let navigation = webView.load(request) else { finish(.failure(.permanent)); return }
                    state.begin(navigation)
                    timeout = Task {
                        try? await Task.sleep(for: .seconds(20))
                        guard !Task.isCancelled else { return }
                        if let latest { finish(.success(latest)) }
                        else { finish(.failure(.timeout)) }
                    }
                    poll = Task {
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(450))
                            guard !Task.isCancelled else { return }
                            await readIfReady()
                        }
                    }
                }
            } onCancel: {
                Task { @MainActor in self.finish(.failure(.cancelled)) }
            }
        }

        private func readIfReady() async {
            let url = webView.url
            switch state.action(url: url, loading: webView.isLoading) {
            case .wait: return
            case .needsAuth: finish(.success(GeminiWebFetcher.signedOut))
            case .read:
                let navigation = state.current
                do {
                    guard let raw = try await webView.evaluateJavaScript(GeminiWebPage.extraction) as? String,
                          !Task.isCancelled, state.owns(navigation), state.committed, webView.url == url,
                          let parsed = await GeminiWebPage.parse(raw),
                          !Task.isCancelled, state.owns(navigation), state.committed, webView.url == url else { return }
                    latest = parsed
                    if parsed.status == .connected || parsed.status == .needsAuth { finish(.success(parsed)) }
                } catch {
                    guard !Task.isCancelled, state.owns(navigation) else { return }
                    fail(error as NSError, stage: .script)
                }
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            // Accept a client-side redirect after a document has committed. A late
            // callback from the previous reader cannot replace our initial load.
            guard let navigation, state.owns(navigation) || state.committed else { return }
            state.begin(navigation)
            latest = nil
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if let navigation { state.commit(navigation) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if state.owns(navigation) { fail(error as NSError, stage: .provisional) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if state.owns(navigation) { fail(error as NSError, stage: .navigation) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            fail(NSError(domain: WKErrorDomain, code: WKError.webContentProcessTerminated.rawValue), stage: .content)
        }

        private func fail(_ error: NSError, stage: WebNavigationLog.Stage) {
            guard continuation != nil else { return }
            let log = WebNavigationLog(error, stage: stage, url: webView.url)
            Self.logger.error("stage=\(log.stage.rawValue, privacy: .public) domain=\(log.domain, privacy: .public) code=\(log.code, privacy: .public) host=\(log.host, privacy: .public)")
            finish(.failure(WebFailure(error)))
        }

        func finish(_ result: WebReadResult) {
            guard let continuation else { return }
            self.continuation = nil
            poll?.cancel()
            timeout?.cancel()
            poll = nil
            timeout = nil
            if webView.navigationDelegate === self {
                webView.navigationDelegate = nil
                webView.stopLoading()
            }
            continuation.resume(returning: result)
        }
    }
}

extension WebFailure {
    init(_ error: NSError) {
        switch (error.domain, error.code) {
        case (NSURLErrorDomain, NSURLErrorCancelled), ("WebKitErrorDomain", 102):
            self = .cancelled
        case (NSURLErrorDomain, NSURLErrorTimedOut), (NSURLErrorDomain, NSURLErrorCannotFindHost),
             (NSURLErrorDomain, NSURLErrorCannotConnectToHost), (NSURLErrorDomain, NSURLErrorNetworkConnectionLost),
             (NSURLErrorDomain, NSURLErrorNotConnectedToInternet), (NSURLErrorDomain, NSURLErrorDNSLookupFailed):
            self = .network
        case (WKErrorDomain, WKError.webContentProcessTerminated.rawValue):
            self = .terminated
        default: self = .permanent
        }
    }
}

struct WebNavigationLog {
    enum Stage: String { case provisional, navigation, content, script }

    let domain: String
    let code: Int
    let stage: Stage
    let host: String

    init(_ error: NSError, stage: Stage, url: URL?) {
        let allowed = [NSURLErrorDomain, "WebKitErrorDomain", WKErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain]
        domain = allowed.contains(error.domain) ? error.domain : "other"
        code = error.code
        self.stage = stage
        let name = url?.host?.lowercased() ?? ""
        host = ["gemini.google.com", "accounts.google.com"].contains(name) ? name : "other"
    }
}

struct WebNavigationState {
    enum Action { case wait, read, needsAuth }

    private(set) var current: AnyObject?
    private(set) var committed = false
    private var loginSince: ContinuousClock.Instant?

    mutating func begin(_ navigation: AnyObject) {
        current = navigation
        committed = false
        loginSince = nil
    }

    func owns(_ navigation: AnyObject?) -> Bool { current != nil && current === navigation }

    mutating func commit(_ navigation: AnyObject) {
        guard owns(navigation) else { return }
        committed = true
        loginSince = nil
    }

    mutating func action(url: URL?, loading: Bool, now: ContinuousClock.Instant = .now) -> Action {
        guard committed, url?.scheme == "https" else { loginSince = nil; return .wait }
        if url?.host?.lowercased() == "accounts.google.com" {
            guard !loading else { loginSince = nil; return .wait }
            guard let loginSince else { loginSince = now; return .wait }
            return now - loginSince >= .milliseconds(1_500) ? .needsAuth : .wait
        }
        loginSince = nil
        // SPA subresources may still be loading after usage bars are visible.
        return url?.host?.lowercased() == "gemini.google.com" ? .read : .wait
    }
}

struct GeminiWebPage: Decodable, Sendable {
    let url: URL
    let title: String
    let bodyText: String
    let progressBars: [GeminiWebUsageParser.ProgressBar]

    static func parse(_ raw: String) async -> ProviderSnapshot? {
        let task = Task.detached(priority: .utility) { () -> ProviderSnapshot? in
            guard !Task.isCancelled, raw.utf8.count <= 1_048_576,
                  let page = try? JSONDecoder().decode(Self.self, from: Data(raw.utf8)),
                  !Task.isCancelled else { return nil }
            return GeminiWebUsageParser().parse(bodyText: page.bodyText, progressBars: page.progressBars,
                                                url: page.url, title: page.title)
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    static let extraction = #"""
    (() => {
      const clip = text => (text || '').slice(0, 512);
      const bodyText = (document.body?.innerText || '').slice(0, 100000);
      const quota = /\b(?:usage|quota|limits?|used|remaining|available|consumed|left|daily|weekly|five[- ]hour)\b|(?:^|[^0-9.,])(?:5|24)[ -]{0,8}(?:h\b|hours?\b|小[时時])|(?:^|[^0-9.,])7[ -]{0,8}(?:d\b|days?\b|天)|已用|已使用|已消耗|用量|每[日周週]|配[额額]|[额額]度|限[额額]|剩[余餘]|可用/i;
      const loading = /\b(?:loading|downloading|uploading)\b|加载中|載入中/i;
      const pageHasQuota = quota.test(bodyText) && !loading.test(bodyText);
      const progressBars = [];
      const bars = document.querySelectorAll('[role="progressbar"], progress');
      for (let i = 0; i < Math.min(bars.length, 256) && progressBars.length < 64; i++) {
        const bar = bars[i];
        const value = bar.getAttribute('aria-valuenow') ?? bar.getAttribute('value');
        const max = bar.getAttribute('aria-valuemax') ?? bar.getAttribute('max') ?? (bar.tagName === 'PROGRESS' ? 1 : 100);
        if (value === null || value.length > 64 || max.length > 64 || !value.trim() ||
            !Number.isFinite(+value) || !Number.isFinite(+max) || +max <= 0 || +value < 0 || +value > +max) continue;
        const ariaLabel = clip([clip(bar.getAttribute('aria-label')), clip(bar.getAttribute('aria-valuetext'))].join(' ').trim());
        const reference = clip(clip(bar.getAttribute('aria-labelledby')).split(/\s{1,64}/, 8)
          .filter(Boolean).map(id => clip(document.getElementById(id)?.textContent)).join(' ').trim());
        const parent = clip(bar.parentElement?.innerText).trim();
        if (loading.test(ariaLabel || reference || parent)) continue;
        const nearby = [ariaLabel, reference, parent].join(' ').trim();
        const anonymousAllowed = !nearby && pageHasQuota;
        if (bar.tagName === 'PROGRESS' && !quota.test(nearby) && !anonymousAllowed) continue;
        const container = bar.closest('[role="region"], section, article, li') || bar.parentElement?.parentElement;
        const containerText = clip(container?.innerText).trim();
        const label = reference || (quota.test(parent) ? parent : (anonymousAllowed ? '' : containerText || parent));
        if (!quota.test(ariaLabel) && !quota.test(label) && !(anonymousAllowed && !ariaLabel && !label)) continue;
        progressBars.push({label, valueNow: +value, valueMax: +max, ariaLabel});
      }
      return JSON.stringify({url: location.origin + location.pathname, title: clip(document.title),
        bodyText, progressBars});
    })()
    """#
}
