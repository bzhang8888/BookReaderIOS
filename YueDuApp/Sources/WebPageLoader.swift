import Foundation
import UIKit
import WebKit
import BookSourceModel
import NetworkClient

/// The app's HTTP client: plain `URLSession` requests, with a real browser (an off-screen
/// `WKWebView`) behind them for the two cases a plain request can't handle --
/// - a rule URL that asks for one (`"webView": true`, optionally with `webJs`), and
/// - a site that answers with a Cloudflare "are you human" page. Cloudflare's automatic
///   challenge usually passes by itself in a real browser; when it wants a click instead, the
///   request fails with `.humanVerificationRequired` and the UI offers `WebVerificationView`.
/// The browser shares `WKWebsiteDataStore.default()` with the verification sheet, so a clearance
/// earned there is used here too.
struct WebViewHTTPClient: HTTPClient {
    private let base = URLSessionHTTPClient()

    func fetch(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.useWebView, request.method == "GET" {
            return try await WebPageLoader.shared.load(request)
        }
        do {
            return try await base.fetch(request)
        } catch HTTPClientError.humanVerificationRequired(let url, let userAgent) where request.method == "GET" {
            // Try the real browser: the automatic challenge, or a clearance cookie URLSession's
            // own requests can't use, may get us through without bothering the user.
            if let page = try? await WebPageLoader.shared.load(request, challengeIsFailure: true) {
                return page
            }
            throw HTTPClientError.humanVerificationRequired(url: url, userAgent: userAgent)
        }
    }
}

/// Loads pages in an off-screen `WKWebView`, one at a time.
@MainActor
final class WebPageLoader {
    static let shared = WebPageLoader()

    /// How long to let an automatic challenge run before giving up on it.
    private let challengeWait: TimeInterval = 12
    /// Hosts whose challenge needed a human recently: skip the browser attempt for a while so a
    /// multi-source search doesn't queue a dozen doomed 12-second loads.
    private var needsHumanUntil: [String: Date] = [:]
    private var queue: Task<Void, Never>?
    private var pending = 0
    /// Beyond this many waiting loads, challenge fallbacks fail fast instead of queueing.
    private let maxPendingFallbacks = 3

    private init() {}

    func markVerified(host: String) {
        needsHumanUntil[host] = nil
    }

    /// - Parameter challengeIsFailure: throw `.humanVerificationRequired` when the page is still
    ///   a challenge after `challengeWait` (otherwise the challenge page itself is returned).
    func load(_ request: HTTPRequest, challengeIsFailure: Bool = true) async throws -> HTTPResponse {
        let host = URL(string: request.url)?.host ?? ""
        if let until = needsHumanUntil[host], until > Date() {
            throw HTTPClientError.humanVerificationRequired(url: request.url, userAgent: request.userAgent)
        }
        // `webView: true` pages always queue (they need the browser); challenge fallbacks
        // during a many-source search don't pile up.
        if !request.useWebView, pending >= maxPendingFallbacks {
            throw HTTPClientError.humanVerificationRequired(url: request.url, userAgent: request.userAgent)
        }
        pending += 1
        defer { pending -= 1 }
        // Serialise: each load waits for the previous one.
        let previous = queue
        let task = Task { @MainActor () -> Result<HTTPResponse, Error> in
            await previous?.value
            do { return .success(try await self.performLoad(request)) } catch { return .failure(error) }
        }
        queue = Task { _ = await task.value }
        let result = await task.value
        switch result {
        case .success(let response):
            if HumanVerification.isChallengePage(response.body) {
                needsHumanUntil[host] = Date().addingTimeInterval(5 * 60)
                if challengeIsFailure {
                    throw HTTPClientError.humanVerificationRequired(url: request.url, userAgent: request.userAgent)
                }
            }
            return response
        case .failure(let error):
            if !request.useWebView { needsHumanUntil[host] = Date().addingTimeInterval(5 * 60) }
            throw error
        }
    }

    private func performLoad(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard let url = URL(string: request.url) else { throw HTTPClientError.invalidURL(request.url) }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        webView.customUserAgent = request.userAgent ?? BookSource.defaultUserAgent
        // Off-screen but in a window, so timers and JS run at full speed.
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        let host = Self.keyWindow()
        host?.insertSubview(webView, at: 0)
        defer { webView.removeFromSuperview() }

        var urlRequest = URLRequest(url: url, timeoutInterval: request.timeout)
        for (key, value) in request.headers where key.caseInsensitiveCompare("User-Agent") != .orderedSame {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        await WebCookieBridge.copyURLSessionCookiesToWebView(for: url)
        let observer = NavigationObserver()
        webView.navigationDelegate = observer
        webView.load(urlRequest)

        let deadline = Date().addingTimeInterval(request.timeout + challengeWait)
        try await observer.waitForFirstFinish(timeout: request.timeout + 5)
        // A challenge page reloads itself into the real page once it passes; keep polling.
        while Date() < deadline {
            let onChallenge = await webView.evaluate(HumanVerification.challengeProbeScript) as? Bool ?? false
            if !onChallenge { break }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        // Give scripts that render the content a moment after load.
        try await Task.sleep(nanoseconds: 600_000_000)

        var body: String
        if let webJs = request.webJs, !webJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body = Self.string(from: await webView.evaluate(webJs))
        } else {
            body = Self.string(from: await webView.evaluate("document.documentElement.outerHTML"))
        }
        if body.isEmpty {
            body = Self.string(from: await webView.evaluate("document.documentElement.outerHTML"))
        }
        await WebCookieBridge.copyWebViewCookiesToURLSession()
        return HTTPResponse(finalURL: webView.url?.absoluteString ?? request.url, statusCode: 200, body: body)
    }

    private static func string(from value: Any?) -> String {
        switch value {
        case let string as String: return string
        case let number as NSNumber: return number.stringValue
        case nil: return ""
        default:
            if let data = try? JSONSerialization.data(withJSONObject: value as Any), let text = String(data: data, encoding: .utf8) { return text }
            return "\(value!)"
        }
    }

    static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow } ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first?.windows.first
    }
}

/// Records when the web view's first navigation finishes (or fails).
@MainActor
private final class NavigationObserver: NSObject, WKNavigationDelegate {
    private(set) var finished = false
    private(set) var failure: Error?

    func waitForFirstFinish(timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !finished {
            guard Date() < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if let failure { throw failure }
    }

    private func complete(_ error: Error?) {
        guard !finished else { return }
        finished = true
        failure = error
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { complete(nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { complete(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A challenge page answers 403/503; WebKit still shows it, so only real failures land here.
        complete(error)
    }
}

extension WKWebView {
    /// `evaluateJavaScript` through its completion handler: the async overload traps when a
    /// script evaluates to `undefined` on some iOS versions.
    @MainActor
    func evaluate(_ script: String) async -> Any? {
        await withCheckedContinuation { continuation in
            evaluateJavaScript(script) { value, _ in continuation.resume(returning: value) }
        }
    }
}

/// `WKWebView` and `URLSession` keep separate cookie jars on iOS. After a page passes a
/// challenge in the browser, its cookies (Cloudflare's `cf_clearance` among them) are copied over
/// so plain requests can carry them too.
enum WebCookieBridge {
    @MainActor
    static func copyWebViewCookiesToURLSession() async {
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        for cookie in cookies {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    /// The other direction, for one site: a book-source login's cookies (kept for URLSession)
    /// go along when its pages load in the browser.
    @MainActor
    static func copyURLSessionCookiesToWebView(for url: URL) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in HTTPCookieStorage.shared.cookies(for: url) ?? [] {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }
}
