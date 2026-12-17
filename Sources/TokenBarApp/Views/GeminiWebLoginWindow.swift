import AppKit
import SwiftUI
import TokenBarCore
import WebKit

private final class GeminiLoginWindow: NSWindow {
    // A focused WKWebView can consume Escape before a SwiftUI shortcut sees it.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            performClose(nil)
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
final class GeminiWebLoginWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var page: GeminiLoginPage?
    private var onComplete: (() -> Void)?

    func show(onComplete: @escaping () -> Void) {
        self.onComplete = onComplete
        if let existing = window {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let page = GeminiLoginPage()
        self.page = page
        let contentView = GeminiWebLoginView(
            page: page,
            onFinish: { [weak self] in self?.finishAndClose() },
            onCancel: { [weak self] in self?.window?.close() }
        )

        let hosting = NSHostingController(rootView: contentView)
        let win = GeminiLoginWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "登录 Google · 同步 Gemini 网页版"
        win.titlebarAppearsTransparent = false
        win.center()
        win.contentViewController = hosting
        win.delegate = self
        win.isReleasedWhenClosed = false
        window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func finishAndClose() {
        guard let window, page?.state == .usage, let callback = onComplete else { return }
        onComplete = nil
        window.close()
        callback()
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        onComplete = nil
        page?.stop()
        page = nil
        window = nil
    }
}

private struct GeminiWebLoginView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let page: GeminiLoginPage
    let onFinish: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Button { page.webView?.goBack() } label: {
                        Image(systemName: "chevron.left")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("后退")
                    .help("后退")

                    Button { page.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("刷新页面")
                    .help("刷新页面")
                }

                HStack(spacing: 6) {
                    if page.state == .loading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle()
                            .fill(page.state.tint)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                    Text(page.state.message)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: Capsule())

                Spacer()

                if page.state == .other {
                    Button("打开用量页") { page.openUsage() }
                }
                Button("取消", action: onCancel)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("完成并同步", action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .disabled(page.state != .usage)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.bar))

            Divider()

            SharedGeminiWebView(page: page)
        }
        .frame(minWidth: 780, minHeight: 540)
    }
}

@MainActor @Observable
private final class GeminiLoginPage: NSObject, WKNavigationDelegate {
    enum State: Equatable {
        case loading, signIn, usage, other, failed(String)

        static func loaded(_ url: URL?) -> State {
            guard let url, url.scheme == "https" else { return .other }
            switch url.host?.lowercased() {
            case "accounts.google.com": return .signIn
            case "gemini.google.com" where url.lastPathComponent == "usage": return .usage
            default: return .other
            }
        }

        var message: String {
            switch self {
            case .loading: "正在加载页面…"
            case .signIn: "请先登录 Google 账号，进入 Gemini 用量页后再同步。"
            case .usage: "已打开用量页，请确认已登录并能看到用量后再同步。"
            case .other: "尚未进入 Gemini 用量页。"
            case .failed(let reason): reason
            }
        }

        var tint: Color {
            switch self {
            case .loading: .secondary
            case .signIn, .other: Color(nsColor: .systemOrange)
            case .usage: .accentColor
            case .failed: Color(nsColor: .systemRed)
            }
        }
    }

    private(set) var state = State.loading
    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored private var current: WKNavigation?
    @ObservationIgnored private var urlObservation: NSKeyValueObservation?

    func attach(_ webView: WKWebView) {
        self.webView = webView
        webView.navigationDelegate = self
        // Same-document navigation in the Gemini web app need not produce another didFinish.
        urlObservation = webView.observe(\.url, options: .new) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, let view = self.webView, !view.isLoading, self.current == nil else { return }
                switch self.state {
                case .loading, .failed: return
                case .signIn, .usage, .other: self.state = .loaded(view.url)
                }
            }
        }
        openUsage()
    }

    func openUsage() {
        if state != .loading { state = .loading }
        current = webView?.load(URLRequest(url: GeminiWebFetcher.usageURL))
        if current == nil { state = .failed("无法打开用量页，请刷新重试。") }
    }

    func reload() {
        if case .failed = state { openUsage() } else { webView?.reload() }
    }

    func stop() {
        urlObservation = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
        current = nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        current = navigation
        state = .loading
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
            current = nil
            state = .failed("页面加载失败（HTTP \(http.statusCode)），请刷新重试。")
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let current, current === navigation else { return }
        self.current = nil
        state = .loaded(webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(navigation, error: error)
    }

    private func fail(_ navigation: WKNavigation?, error: Error) {
        guard let current, current === navigation else { return }
        self.current = nil
        if (error as? URLError)?.code == .timedOut {
            state = .failed("页面加载超时，请刷新重试。")
        } else {
            state = .failed("页面加载失败，请检查网络后刷新。")
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        current = nil
        state = .failed("网页进程已退出，请刷新重试。")
    }
}

private struct SharedGeminiWebView: NSViewRepresentable {
    let page: GeminiLoginPage

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = GeminiWebFetcher.webDataStore
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = GeminiWebFetcher.safariUserAgent
        page.attach(webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
