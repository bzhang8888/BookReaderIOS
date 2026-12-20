import Foundation
import UIKit
import WebKit
import BookSourceModel
import NetworkClient

/// The app's HTTP client: plain `URLSession` requests, with a real browser behind them for what a
/// plain request can't handle:
/// - **Cloudflare-protected sites.** On iOS, Cloudflare honours a clearance cookie inside
///   WKWebView but keeps challenging URLSession requests that carry the very same cookie, UA and
///   IP (Aidoku hit the same wall, Aidoku/Aidoku#1034: an in-page `fetch()` in the WebView got
///   200 while URLSession got 403 `cf-mitigated: challenge`). So once a host has shown a
///   challenge, every request to it -- GET or POST -- is sent as `fetch()` from inside a
///   background WebView sitting on that site's origin. Raw bytes come back, so rules see the
///   server's HTML (not a re-rendered DOM) and GBK pages decode as before.
/// - **`"webView": true` rule URLs** (pages that need JS to render): loaded as a real page in an
///   off-screen WebView, optionally running the rule's `webJs`.
/// A challenge that needs a person throws `.humanVerificationRequired`; the reader/detail pages
/// then offer `WebVerificationView`, which shares the same `WKWebsiteDataStore.default()`.
struct WebViewHTTPClient: HTTPClient {
    private let base = URLSessionHTTPClient()

    func fetch(_ request: HTTPRequest) async throws -> HTTPResponse {
        // Fetched on the main actor: `shared` is a main-actor singleton, and touching it first
        // from this (background) context ran its initialiser off the main thread -- the runtime's
        // isolation check then killed the app a few seconds after launch.
        let loader = await WebPageLoader.onMain()
        if request.method == "GET", let cached = await loader.cachedPage(for: request) {
            return cached
        }
        if request.useWebView, request.method == "GET" {
            return try await loader.render(request)
        }
        if await loader.isBrowserOnly(request.url) {
            return try await loader.browserFetch(request, isFallback: false)
        }
        do {
            return try await base.fetch(request)
        } catch HTTPClientError.humanVerificationRequired {
            await loader.markBrowserOnly(request.url)
            return try await loader.browserFetch(request, isFallback: true)
        }
    }
}

/// Background WebViews: one parked on each challenged site's origin for in-page `fetch()`, plus
/// throwaway ones that render `webView: true` pages or let an automatic challenge run. Work is
/// serialised (one browser task at a time).
@MainActor
final class WebPageLoader {
    static let shared = WebPageLoader()

    /// `shared`, reached from the main actor (see `WebViewHTTPClient.fetch`).
    static func onMain() -> WebPageLoader { shared }

    /// How long an automatic challenge may run before it's handed to the user.
    private let challengeWait: TimeInterval = 20
    /// Hosts whose challenge needed a person recently: fail fast for a while instead of queueing
    /// doomed solves (a many-source search would otherwise stall behind them).
    private var needsHumanUntil: [String: Date] = [:]
    private var queue: Task<Void, Never>?
    private var pending = 0
    /// Beyond this many waiting tasks, first-time challenge fallbacks fail fast.
    private let maxPendingFallbacks = 3

    /// Origin -> the WebView parked on it for in-page fetches (a few, most recent kept).
    private var proxies: [String: WKWebView] = [:]
    private var proxyOrder: [String] = []
    private let maxProxies = 4

    /// GET pages fetched through the browser, reused for a minute (a detail page that is also
    /// the toc page is then fetched once).
    private var pageCache: [String: (response: HTTPResponse, at: Date)] = [:]
    private let pageCacheLifetime: TimeInterval = 60

    /// Hosts that showed a challenge: their requests go through the browser for a week.
    private static let browserOnlyKey = "webPageLoader.browserOnlyHosts"
    private let browserOnlyLifetime: TimeInterval = 7 * 24 * 3600
    private var browserOnlyHosts: [String: Double]

    private init() {
        browserOnlyHosts = UserDefaults.standard.dictionary(forKey: Self.browserOnlyKey) as? [String: Double] ?? [:]
    }

    // MARK: - Bookkeeping

    private static func host(_ url: String) -> String { URL(string: url)?.host?.lowercased() ?? "" }

    func isBrowserOnly(_ url: String) -> Bool {
        let host = Self.host(url)
        guard let since = browserOnlyHosts[host] else { return false }
        if Date().timeIntervalSince1970 - since > browserOnlyLifetime {
            browserOnlyHosts[host] = nil
            UserDefaults.standard.set(browserOnlyHosts, forKey: Self.browserOnlyKey)
            return false
        }
        return true
    }

    func markBrowserOnly(_ url: String) {
        let host = Self.host(url)
        guard !host.isEmpty else { return }
        browserOnlyHosts[host] = Date().timeIntervalSince1970
        UserDefaults.standard.set(browserOnlyHosts, forKey: Self.browserOnlyKey)
    }

    func markVerified(host: String) {
        needsHumanUntil[host.lowercased()] = nil
        markBrowserOnly("https://\(host)/")
    }

    func cachedPage(for request: HTTPRequest) -> HTTPResponse? {
        guard request.method == "GET", request.webJs == nil, let entry = pageCache[request.url] else { return nil }
        guard Date().timeIntervalSince(entry.at) < pageCacheLifetime else {
            pageCache[request.url] = nil
            return nil
        }
        return entry.response
    }

    private func remember(_ response: HTTPResponse, for request: HTTPRequest) {
        guard request.method == "GET", request.webJs == nil else { return }
        pageCache[request.url] = (response, Date())
    }

    private func humanNeeded(_ request: HTTPRequest) -> HTTPClientError {
        .humanVerificationRequired(url: request.url, userAgent: request.userAgent)
    }

    /// Runs `work` after every earlier browser task has finished.
    private func serialised<T>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = queue
        let task = Task { @MainActor () -> Result<T, Error> in
            await previous?.value
            do { return .success(try await work()) } catch { return .failure(error) }
        }
        queue = Task { _ = await task.value }
        return try await task.value.get()
    }

    // MARK: - Entry points

    /// A request for a challenged host, sent from inside the browser. If the site challenges the
    /// browser too, its automatic challenge gets a chance to run, then the fetch is retried once.
    func browserFetch(_ request: HTTPRequest, isFallback: Bool) async throws -> HTTPResponse {
        let host = Self.host(request.url)
        if let cached = cachedPage(for: request) { return cached }
        if let until = needsHumanUntil[host], until > Date() { throw humanNeeded(request) }
        if isFallback, pending >= maxPendingFallbacks { throw humanNeeded(request) }
        pending += 1
        defer { pending -= 1 }

        return try await serialised { [self] in
            if let cached = cachedPage(for: request) { return cached }
            var response = try await inPageFetch(request)
            if isChallenge(response) {
                // Let Cloudflare's automatic check run in a real page load, then try again.
                let solveURL = request.method == "GET" ? request.url : Self.origin(of: request.url) ?? request.url
                let solved = try await solveChallenge(url: solveURL, userAgent: request.userAgent, timeout: request.timeout)
                if solved { response = try await inPageFetch(request) }
                if !solved || isChallenge(response) {
                    needsHumanUntil[host] = Date().addingTimeInterval(5 * 60)
                    throw humanNeeded(request)
                }
            }
            remember(response, for: request)
            return response
        }
    }

    /// A `webView: true` page: loaded and rendered in a real page, optionally through `webJs`.
    func render(_ request: HTTPRequest) async throws -> HTTPResponse {
        let host = Self.host(request.url)
        if let until = needsHumanUntil[host], until > Date() { throw humanNeeded(request) }
        pending += 1
        defer { pending -= 1 }
        return try await serialised { [self] in
            let page = try await loadPage(url: request.url, headers: request.headers, userAgent: request.userAgent, timeout: request.timeout)
            if page.stillChallenged {
                markBrowserOnly(request.url)
                needsHumanUntil[host] = Date().addingTimeInterval(5 * 60)
                throw humanNeeded(request)
            }
            var body: String
            if let webJs = request.webJs, !webJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                body = Self.string(from: await page.webView.evaluate(webJs))
            } else {
                body = ""
            }
            if body.isEmpty {
                body = Self.string(from: await page.webView.evaluate("document.documentElement.outerHTML"))
            }
            page.webView.removeFromSuperview()
            let response = HTTPResponse(finalURL: page.webView.url?.absoluteString ?? request.url, statusCode: 200, body: body)
            remember(response, for: request)
            return response
        }
    }

    // MARK: - In-page fetch

    private static func origin(of url: String) -> String? {
        guard let components = URLComponents(string: url), let scheme = components.scheme, let host = components.host else { return nil }
        return "\(scheme)://\(host)" + (components.port.map { ":\($0)" } ?? "") + "/"
    }

    /// The WebView parked on `url`'s origin (a blank local page with that origin, so `fetch()`
    /// is same-origin and carries the site's cookies -- no network load needed to set it up).
    private func proxy(for url: String, userAgent: String?) async throws -> WKWebView {
        guard let origin = Self.origin(of: url), let originURL = URL(string: origin) else { throw HTTPClientError.invalidURL(url) }
        let agent = userAgent ?? BookSource.defaultUserAgent
        if let existing = proxies[origin] {
            if existing.customUserAgent != agent { existing.customUserAgent = agent }
            proxyOrder.removeAll { $0 == origin }
            proxyOrder.append(origin)
            return existing
        }
        let webView = Self.makeBackgroundWebView(userAgent: agent)
        let observer = NavigationObserver()
        webView.navigationDelegate = observer
        webView.loadHTMLString("<!doctype html><html><head><meta charset=\"utf-8\"></head><body></body></html>", baseURL: originURL)
        try await observer.waitForFirstFinish(timeout: 10)
        webView.navigationDelegate = nil
        proxies[origin] = webView
        proxyOrder.append(origin)
        while proxyOrder.count > maxProxies {
            let evicted = proxyOrder.removeFirst()
            proxies.removeValue(forKey: evicted)?.removeFromSuperview()
        }
        return webView
    }

    /// Request headers `fetch()` won't let a page set (the WebView supplies its own).
    private static let forbiddenHeaders: Set<String> = [
        "user-agent", "cookie", "host", "connection", "content-length", "accept-encoding", "origin", "referer",
    ]

    /// Starts the fetch in the page and parks its result on `window.__yueduFetch[id]`; Swift
    /// polls for it with plain `evaluateJavaScript`. (`callAsyncJavaScript`'s Swift form lives in
    /// the libswiftWebKit overlay, which isn't on every iOS -- the app died at launch where it was
    /// missing.)
    private static func fetchScript(id: String, argumentsJSON: String) -> String {
        """
        (function () {
          var a = \(argumentsJSON);
          window.__yueduFetch = window.__yueduFetch || {};
          var slot = window.__yueduFetch;
          slot['\(id)'] = null;
          var init = { method: a.method, headers: a.headers, credentials: 'include', redirect: 'follow' };
          if (a.referrer) { init.referrer = a.referrer; }
          if (a.body) {
            var bin = atob(a.body); var bytes = new Uint8Array(bin.length);
            for (var i = 0; i < bin.length; i++) { bytes[i] = bin.charCodeAt(i); }
            init.body = bytes;
          }
          var controller = new AbortController();
          setTimeout(function () { controller.abort(); }, a.timeout * 1000);
          init.signal = controller.signal;
          var status = 0, finalURL = '', headers = {};
          fetch(a.url, init).then(function (response) {
            status = response.status; finalURL = response.url;
            response.headers.forEach(function (value, key) { headers[key] = value; });
            return response.arrayBuffer();
          }).then(function (buffer) {
            var data = new Uint8Array(buffer), text = '';
            for (var i = 0; i < data.length; i += 0x8000) { text += String.fromCharCode.apply(null, data.subarray(i, i + 0x8000)); }
            slot['\(id)'] = JSON.stringify({ ok: true, status: status, url: finalURL, headers: headers, body: btoa(text) });
          }).catch(function (error) {
            slot['\(id)'] = JSON.stringify({ ok: false, error: String(error) });
          });
          return true;
        })()
        """
    }

    private func inPageFetch(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard URL(string: request.url) != nil else { throw HTTPClientError.invalidURL(request.url) }
        let webView = try await proxy(for: request.url, userAgent: request.userAgent)
        await WebCookieBridge.copyURLSessionCookiesToWebView(for: URL(string: request.url)!)
        var headers: [String: String] = [:]
        var referrer = ""
        for (key, value) in request.headers {
            let lower = key.lowercased()
            if lower == "referer" { referrer = value }
            if !Self.forbiddenHeaders.contains(lower) { headers[key] = value }
        }
        let arguments: [String: Any] = [
            "url": request.url, "method": request.method, "headers": headers, "referrer": referrer,
            "body": request.body?.base64EncodedString() ?? "", "timeout": request.timeout,
        ]
        let argumentsJSON = String(data: try JSONSerialization.data(withJSONObject: arguments), encoding: .utf8) ?? "{}"
        let id = UUID().uuidString
        _ = await webView.evaluate(Self.fetchScript(id: id, argumentsJSON: argumentsJSON))

        let deadline = Date().addingTimeInterval(request.timeout + 5)
        var resultText: String?
        while Date() < deadline {
            if let text = await webView.evaluate("(window.__yueduFetch || {})['\(id)'] || ''") as? String, !text.isEmpty {
                resultText = text
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        _ = await webView.evaluate("if (window.__yueduFetch) { delete window.__yueduFetch['\(id)']; } true")
        guard let resultText, let resultData = resultText.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: resultData) else {
            throw URLError(.timedOut)
        }
        if let object = value as? [String: Any], (object["ok"] as? Bool) == false {
            throw URLError(.cannotLoadFromNetwork, userInfo: [NSLocalizedDescriptionKey: object["error"] as? String ?? "fetch failed"])
        }
        guard let object = value as? [String: Any],
              let encoded = object["body"] as? String, let data = Data(base64Encoded: encoded) else {
            throw URLError(.cannotParseResponse)
        }
        var headerFields: [String: String] = [:]
        for (key, value) in object["headers"] as? [String: Any] ?? [:] { headerFields[key] = "\(value)" }
        let contentType = headerFields.first { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?.value
        let text = CharsetDetector.decode(data, charset: CharsetDetector.detect(contentTypeHeader: contentType, rawBytes: data))
        let status = (object["status"] as? NSNumber)?.intValue ?? 0
        return HTTPResponse(
            finalURL: (object["url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? request.url,
            statusCode: status, body: text, headers: headerFields, rawBody: data
        )
    }

    private func isChallenge(_ response: HTTPResponse) -> Bool {
        HumanVerification.isChallenge(statusCode: response.statusCode, headers: response.headers, body: response.body)
    }

    // MARK: - Page loads

    private struct LoadedPage {
        let webView: WKWebView
        let stillChallenged: Bool
    }

    /// Opens `url` in a throwaway WebView and waits while Cloudflare's automatic check runs.
    /// Passed = the page no longer shows the challenge (the same test Legado makes) and the last
    /// main-frame response wasn't `cf-mitigated: challenge` (Mihon's signal). An interactive
    /// challenge (Cloudflare posts `interactiveBegin`) ends the wait at once -- that needs a person.
    private func loadPage(url: String, headers: [String: String], userAgent: String?, timeout: TimeInterval) async throws -> LoadedPage {
        guard let pageURL = URL(string: url) else { throw HTTPClientError.invalidURL(url) }
        let webView = Self.makeBackgroundWebView(userAgent: userAgent ?? BookSource.defaultUserAgent)
        var urlRequest = URLRequest(url: pageURL, timeoutInterval: timeout)
        for (key, value) in headers where !Self.forbiddenHeaders.contains(key.lowercased()) || key.lowercased() == "referer" {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        await WebCookieBridge.copyURLSessionCookiesToWebView(for: pageURL)
        let observer = NavigationObserver()
        webView.navigationDelegate = observer
        webView.configuration.userContentController.add(observer, name: NavigationObserver.interactiveMessage)
        webView.configuration.userContentController.addUserScript(WKUserScript(
            source: NavigationObserver.interactiveListener, injectionTime: .atDocumentStart, forMainFrameOnly: false
        ))
        defer { webView.configuration.userContentController.removeScriptMessageHandler(forName: NavigationObserver.interactiveMessage) }
        webView.load(urlRequest)

        try await observer.waitForFirstFinish(timeout: timeout + 5)
        let deadline = Date().addingTimeInterval(challengeWait)
        var challenged = true
        while Date() < deadline, !observer.interactive {
            let onPage = await webView.evaluate(HumanVerification.challengeProbeScript) as? Bool ?? false
            if !onPage, !observer.lastResponseChallenged, !webView.isLoading {
                challenged = false
                break
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        // Scripts that render the content get a moment after load.
        if !challenged { try await Task.sleep(nanoseconds: 600_000_000) }
        return LoadedPage(webView: webView, stillChallenged: challenged)
    }

    /// Runs a page load purely to clear a challenge; true when it passed.
    private func solveChallenge(url: String, userAgent: String?, timeout: TimeInterval) async throws -> Bool {
        let page = try await loadPage(url: url, headers: [:], userAgent: userAgent, timeout: timeout)
        page.webView.removeFromSuperview()
        return !page.stillChallenged
    }

    /// An off-screen WebView on the shared data store, attached to the window (barely visible,
    /// not touchable) so its timers and scripts run at full speed.
    private static func makeBackgroundWebView(userAgent: String) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        webView.customUserAgent = userAgent
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        keyWindow()?.insertSubview(webView, at: 0)
        return webView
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
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first { $0.isKeyWindow } ?? windows.first
    }
}

/// Watches a background page load: first finish/failure, whether the latest main-frame response
/// was a Cloudflare challenge, and whether the challenge turned interactive.
@MainActor
final class NavigationObserver: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let interactiveMessage = "yueduChallenge"
    /// Cloudflare's challenge frame posts `{source: 'cloudflare-challenge', event: ...}` to the
    /// page; `interactiveBegin` means it wants a click (the signal lnreader and Mihon use).
    static let interactiveListener = """
    window.addEventListener('message', function (e) {
      var d = e && e.data;
      if (d && d.source === 'cloudflare-challenge' && d.event === 'interactiveBegin') {
        try { window.webkit.messageHandlers.yueduChallenge.postMessage('interactive'); } catch (x) {}
      }
    });
    """

    private(set) var finished = false
    private(set) var failure: Error?
    private(set) var lastResponseChallenged = false
    private(set) var interactive = false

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

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            lastResponseChallenged = (http.value(forHTTPHeaderField: "cf-mitigated") ?? "").lowercased() == "challenge"
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { complete(nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { complete(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A challenge page answers 403/503 and WebKit still shows it, so only real failures land here.
        complete(error)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == Self.interactiveMessage { interactive = true }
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

/// `WKWebView` and `URLSession` keep separate cookie jars on iOS.
enum WebCookieBridge {
    /// WebView -> URLSession (sites without a challenge still benefit from a login done in the
    /// browser).
    @MainActor
    static func copyWebViewCookiesToURLSession() async {
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        for cookie in cookies where cookie.name != "cf_clearance" {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    /// URLSession -> WebView, for one site: a book-source login's cookies go along when its pages
    /// are fetched in the browser. Cloudflare's own cookies are left to the browser that earned
    /// them.
    @MainActor
    static func copyURLSessionCookiesToWebView(for url: URL) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in HTTPCookieStorage.shared.cookies(for: url) ?? [] where !cookie.name.hasPrefix("cf_") && !cookie.name.hasPrefix("__cf") {
            await withCheckedContinuation { continuation in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }
}
