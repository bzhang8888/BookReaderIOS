import SwiftUI
import WebKit
import BookSourceModel
import NetworkClient

/// One "please prove you're human" request: the page that answered with a challenge and the
/// User-Agent the app asked with (Cloudflare ties its clearance cookie to it).
struct HumanVerificationRequest: Identifiable, Equatable {
    let id = UUID()
    let url: String
    let userAgent: String?

    /// The request behind `error`, if it is (or wraps) `.humanVerificationRequired`.
    init?(error: Error) {
        guard case let HTTPClientError.humanVerificationRequired(url, userAgent)? = error as? HTTPClientError else { return nil }
        self.url = url
        self.userAgent = userAgent
    }

    init(url: String, userAgent: String?) {
        self.url = url
        self.userAgent = userAgent
    }
}

/// Presents `WebVerificationView` from anywhere -- over whatever is on screen, sheets included,
/// via UIKit -- and reports back whether the user got through.
@MainActor
final class WebVerificationCenter {
    static let shared = WebVerificationCenter()

    private var presented: UIViewController?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var currentHost: String?

    /// Shows the browser and waits until the challenge is passed (`true`) or it is closed.
    func verify(_ request: HumanVerificationRequest) async -> Bool {
        finish(false)
        guard let top = Self.topViewController() else { return false }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.currentHost = URL(string: request.url)?.host
            let controller = UIHostingController(rootView: WebVerificationView(request: request) { [weak self] passed in
                self?.finish(passed)
            })
            controller.presentationController?.delegate = DismissWatcher.shared
            presented = controller
            top.present(controller, animated: true)
        }
    }

    func finish(_ passed: Bool) {
        if passed, let host = currentHost {
            WebPageLoader.shared.markVerified(host: host)
        }
        if let presented, presented.presentingViewController != nil {
            presented.dismiss(animated: true)
        }
        presented = nil
        currentHost = nil
        continuation?.resume(returning: passed)
        continuation = nil
    }

    private static func topViewController() -> UIViewController? {
        var top = WebPageLoader.keyWindow()?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// A swipe-down close counts as "not verified".
    private final class DismissWatcher: NSObject, UIAdaptivePresentationControllerDelegate {
        static let shared = DismissWatcher()
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            Task { @MainActor in WebVerificationCenter.shared.finish(false) }
        }
    }
}

/// The in-app browser for a challenge: loads the blocked page with the same User-Agent as the
/// app's requests, notices when the challenge has been passed (the page no longer carries
/// Cloudflare's challenge script -- the same check Legado makes), copies the cookies over to the
/// app's network requests and closes itself.
struct WebVerificationView: View {
    let request: HumanVerificationRequest
    let onFinish: (Bool) -> Void

    @State private var status = "正在打开网页…"
    @State private var sawChallenge = false
    @State private var passed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(.bar)
                VerificationWebView(request: request) { onChallenge in
                    handle(onChallenge: onChallenge)
                }
            }
            .navigationTitle("人机验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { onFinish(false) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { complete() }
                }
            }
        }
    }

    private func handle(onChallenge: Bool) {
        guard !passed else { return }
        if onChallenge {
            sawChallenge = true
            status = "请完成网页上的验证（比如勾选「确认您是真人」），通过后会自动返回"
        } else if sawChallenge {
            status = "验证通过，正在返回…"
            complete()
        } else {
            // Opened straight onto the real page: this browser already holds a clearance.
            status = "网页已正常打开。如果看到了正文，点右上角「完成」"
        }
    }

    private func complete() {
        guard !passed else { return }
        passed = true
        Task {
            await WebCookieBridge.copyWebViewCookiesToURLSession()
            try? await Task.sleep(nanoseconds: 400_000_000)
            onFinish(true)
        }
    }
}

private struct VerificationWebView: UIViewRepresentable {
    let request: HumanVerificationRequest
    let onPageState: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPageState: onPageState) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = request.userAgent ?? BookSource.defaultUserAgent
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        if let url = URL(string: request.url) {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.startPolling(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onPageState: (Bool) -> Void
        private var timer: Timer?

        init(onPageState: @escaping (Bool) -> Void) {
            self.onPageState = onPageState
        }

        /// Whether the latest main-frame response was Cloudflare's challenge (`cf-mitigated`).
        private var lastResponseChallenged = false

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
                lastResponseChallenged = (http.value(forHTTPHeaderField: "cf-mitigated") ?? "").lowercased() == "challenge"
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            check(webView)
        }

        /// Turnstile can pass without a navigation event, so the page is also checked
        /// periodically.
        func startPolling(_ webView: WKWebView) {
            timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self, weak webView] _ in
                Task { @MainActor in
                    guard let self, let webView, !webView.isLoading, webView.url != nil else { return }
                    self.check(webView)
                }
            }
        }

        func stopPolling() {
            timer?.invalidate()
            timer = nil
        }

        private func check(_ webView: WKWebView) {
            Task { @MainActor in
                // Passed only once the page has left the challenge -- not as soon as a
                // cf_clearance appears (Cloudflare writes a provisional one about a second in).
                let onChallenge = await webView.evaluate(HumanVerification.challengeProbeScript) as? Bool ?? false
                onPageState(onChallenge || lastResponseChallenged)
            }
        }
    }
}

/// "这个网站需要人机验证" with a button that opens the browser and, once passed, runs `retry`.
struct HumanVerificationPrompt: View {
    let request: HumanVerificationRequest
    let retry: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label("需要人机验证", systemImage: "checkmark.shield")
        } description: {
            Text("这个网站开启了 Cloudflare 人机验证。在浏览器里验证一次后，就能继续加载了。")
        } actions: {
            Button("在浏览器中验证") {
                Task {
                    if await WebVerificationCenter.shared.verify(request) {
                        await retry()
                    }
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
