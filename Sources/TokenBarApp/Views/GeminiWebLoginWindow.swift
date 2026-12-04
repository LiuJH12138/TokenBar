import AppKit
import SwiftUI
import TokenBarCore
import WebKit

@MainActor
final class GeminiWebLoginWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var onComplete: (() -> Void)?

    func show(onComplete: @escaping () -> Void) {
        self.onComplete = onComplete
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let contentView = GeminiWebLoginView(
            onFinish: { [weak self] in
                self?.finishAndClose()
            },
            onCancel: { [weak self] in
                self?.window?.close()
            }
        )

        let hosting = NSHostingController(rootView: contentView)
        let win = NSWindow(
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
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func finishAndClose() {
        let callback = onComplete
        onComplete = nil
        window?.close()
        callback?()
    }

    func windowWillClose(_ notification: Notification) {
        if let callback = onComplete {
            onComplete = nil
            callback()
        }
        window = nil
    }
}

private struct GeminiWebLoginView: View {
    let onFinish: () -> Void
    let onCancel: () -> Void

    @State private var currentURL: URL? = GeminiWebFetcher.usageURL
    @State private var isLoading = true
    @State private var webViewRef = WebViewHolder()

    private var isOnGeminiUsage: Bool {
        currentURL?.host == "gemini.google.com"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Button {
                        webViewRef.webView?.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help("后退")

                    Button {
                        webViewRef.webView?.reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help("刷新页面")
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(isOnGeminiUsage ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                        .frame(width: 7, height: 7)
                    Text(isOnGeminiUsage ? "已进入 Gemini 页面，随时可点击完成并同步" : "请先登录 Google 账号以访问 gemini.google.com/usage")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: Capsule())

                Spacer()

                Button("取消") {
                    onCancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button("完成并同步") {
                    onFinish()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            SharedGeminiWebView(
                holder: webViewRef,
                currentURL: $currentURL,
                isLoading: $isLoading
            )
        }
        .frame(minWidth: 780, minHeight: 540)
    }
}

@MainActor
private final class WebViewHolder {
    weak var webView: WKWebView?
}

private struct SharedGeminiWebView: NSViewRepresentable {
    let holder: WebViewHolder
    @Binding var currentURL: URL?
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(currentURL: $currentURL, isLoading: $isLoading)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = GeminiWebFetcher.webDataStore
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = GeminiWebFetcher.safariUserAgent
        holder.webView = webView
        webView.load(URLRequest(url: GeminiWebFetcher.usageURL))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var currentURL: URL?
        @Binding var isLoading: Bool

        init(currentURL: Binding<URL?>, isLoading: Binding<Bool>) {
            _currentURL = currentURL
            _isLoading = isLoading
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
            currentURL = webView.url
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
            currentURL = webView.url
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading = false
            currentURL = webView.url
        }
    }
}
