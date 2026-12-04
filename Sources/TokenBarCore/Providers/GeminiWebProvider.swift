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

@MainActor public final class GeminiWebFetcher {
    public static let shared = GeminiWebFetcher()
    public static let webDataStore = WKWebsiteDataStore.default()
    public static let usageURL = URL(string: "https://gemini.google.com/usage")!
    public static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private static let logger = Logger(subsystem: "com.tokenbar.app", category: "GeminiWeb")

    /// Reusable offscreen host window + warm WKWebView so WebKit keeps JS/Angular active
    /// and doesn't cold-boot a new GPU/WebContent process on every refresh.
    private var hostWindow: NSWindow?
    private var sharedWebView: WKWebView?
    private var lastConnectedSnapshot: ProviderSnapshot?

    public init() {}

    public func clearWebSession() async {
        lastConnectedSnapshot = nil
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await Self.webDataStore.dataRecords(ofTypes: types)
        let google = records.filter { $0.displayName == "google.com" || $0.displayName.hasSuffix(".google.com") }
        await Self.webDataStore.removeData(ofTypes: types, for: google)
    }

    public func fetchSnapshot() async -> ProviderSnapshot {
        let webView = ensureWarmWebView()
        let first = await PageRead(webView: webView).run(timeoutSeconds: 20)
        if first.status == .connected {
            lastConnectedSnapshot = first
            return first
        }
        // If cold start timed out or hit a transient navigation error while we have Google cookies, retry once.
        if first.status == .error && !Task.isCancelled {
            Self.logger.info("Gemini Web first attempt failed; retrying once")
            try? await Task.sleep(for: .milliseconds(800))
            if !Task.isCancelled {
                let second = await PageRead(webView: webView).run(timeoutSeconds: 20)
                if second.status == .connected {
                    lastConnectedSnapshot = second
                    return second
                }
                if let cached = lastConnectedSnapshot, Date.now.timeIntervalSince(cached.fetchedAt) < 1800 {
                    return cached
                }
                return second
            }
        }
        return first
    }

    private func ensureWarmWebView() -> WKWebView {
        if let existing = sharedWebView {
            return existing
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Self.webDataStore
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        webView.customUserAgent = Self.safariUserAgent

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
        private var continuation: CheckedContinuation<ProviderSnapshot, Never>?
        private var poll: Task<Void, Never>?
        private var timeout: Task<Void, Never>?
        private let webView: WKWebView
        private var latest: ProviderSnapshot?
        private var accountsLandingSince: Date?
        private var navigationError: String?

        init(webView: WKWebView) {
            self.webView = webView
            super.init()
        }

        func run(timeoutSeconds: Int) async -> ProviderSnapshot {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    self.continuation = continuation
                    guard !Task.isCancelled else { finish(); return }
                    webView.navigationDelegate = self
                    webView.load(URLRequest(url: GeminiWebFetcher.usageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
                    timeout = Task {
                        try? await Task.sleep(for: .seconds(timeoutSeconds))
                        if !Task.isCancelled { finish() }
                    }
                    poll = Task {
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(450))
                            guard !Task.isCancelled else { return }

                            let currentURL = webView.url
                            let host = currentURL?.host?.lowercased()

                            // Only treat accounts.google.com as requiring login once navigation has settled for >= 1.5s,
                            // avoiding false positives during Google's silent SSO cookie refresh bounce.
                            if host == "accounts.google.com", let url = currentURL {
                                if !webView.isLoading {
                                    if let since = accountsLandingSince {
                                        if Date.now.timeIntervalSince(since) >= 1.5 {
                                            latest = GeminiWebUsageParser().parse(bodyText: "", url: url)
                                            finish()
                                            return
                                        }
                                    } else {
                                        accountsLandingSince = .now
                                    }
                                }
                                continue
                            } else {
                                accountsLandingSince = nil
                            }

                            // Do NOT block on !webView.isLoading: Angular SPAs often keep analytics/subresources open
                            // long after the usage bars have already rendered into the DOM.
                            guard host == "gemini.google.com" else { continue }
                            if let raw = try? await webView.evaluateJavaScript(Self.extraction) as? String,
                               let page = try? JSONDecoder().decode(Page.self, from: Data(raw.utf8)), !Task.isCancelled {
                                let parsed = GeminiWebUsageParser().parse(
                                    bodyText: page.bodyText,
                                    progressBars: page.progressBars,
                                    url: page.url,
                                    title: page.title
                                )
                                latest = parsed
                                if parsed.status == .connected {
                                    GeminiWebFetcher.logger.info("Gemini Web synced: \(parsed.windows.count) window(s)")
                                    finish()
                                    return
                                }
                            }
                        }
                    }
                }
            } onCancel: {
                Task { @MainActor in self.finish() }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            // Ignore benign cancellation errors caused by redirects (NSURLErrorCancelled = -999, WebKitFrameLoadInterrupted = 102)
            if nsError.code == NSURLErrorCancelled || nsError.code == 102 { return }
            navigationError = nsError.localizedDescription
            GeminiWebFetcher.logger.error("Gemini Web provisional nav error: \(nsError.localizedDescription, privacy: .public)")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsError = error as NSError
            if nsError.code == NSURLErrorCancelled || nsError.code == 102 { return }
            navigationError = nsError.localizedDescription
            GeminiWebFetcher.logger.error("Gemini Web nav error: \(nsError.localizedDescription, privacy: .public)")
        }

        private func finish() {
            guard let continuation else { return }
            self.continuation = nil
            poll?.cancel()
            timeout?.cancel()
            poll = nil
            timeout = nil
            if webView.navigationDelegate === self {
                webView.navigationDelegate = nil
            }
            webView.stopLoading()

            if let latest {
                continuation.resume(returning: latest)
                return
            }

            let msg = navigationError != nil
                ? "无法访问 gemini.google.com/usage，请检查网络或代理后刷新。"
                : "加载 Gemini 用量页超时，请点此刷新或检查登录状态。"
            GeminiWebFetcher.logger.warning("Gemini Web finished without parsed page; url=\(self.webView.url?.host ?? "nil", privacy: .public)")
            continuation.resume(returning: ProviderSnapshot(
                provider: .geminiWeb,
                status: .error,
                statusMessage: msg,
                sourceDescription: "gemini.google.com/usage"
            ))
        }

        private struct Page: Decodable {
            let url: URL
            let title: String
            let bodyText: String
            let progressBars: [GeminiWebUsageParser.ProgressBar]
        }

        private static let extraction = """
        (() => {
          const progressBars = [...document.querySelectorAll('[role="progressbar"], progress')].flatMap(bar => {
            const value = bar.getAttribute('aria-valuenow') ?? bar.getAttribute('value');
            const max = bar.getAttribute('aria-valuemax') ?? bar.getAttribute('max') ?? (bar.tagName === 'PROGRESS' ? 1 : 100);
            if (value === null || value.trim() === '' || !Number.isFinite(+value) || !(+max > 0)) return [];
            const reference = (bar.getAttribute('aria-labelledby') || '').split(/\\s+/)
              .map(id => document.getElementById(id)?.textContent || '').join(' ').trim();
            const container = bar.closest('[role="region"], section, article, li') || bar.parentElement?.parentElement || bar.parentElement;
            const label = reference || (container?.innerText || bar.parentElement?.innerText || '').slice(0, 512);
            return [{ label, valueNow: +value, valueMax: +max,
                      ariaLabel: [bar.getAttribute('aria-label'), bar.getAttribute('aria-valuetext')].filter(Boolean).join(' ') }];
          });
          return JSON.stringify({url: location.href, title: document.title,
            bodyText: (document.body?.innerText || '').slice(0, 100000), progressBars});
        })()
        """
    }
}
