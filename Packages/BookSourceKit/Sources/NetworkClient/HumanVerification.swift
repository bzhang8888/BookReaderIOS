import Foundation

/// Recognises the interstitial pages anti-bot services put in front of a site -- Cloudflare's
/// "Just a moment..." challenge above all -- so callers can say "verify in the browser" instead
/// of failing with an empty chapter list.
public enum HumanVerification {
    /// Markers only a challenge page carries (Cloudflare's challenge script and form ids).
    private static let bodyMarkers = [
        "window._cf_chl_opt", "/cdn-cgi/challenge-platform/", "cf-browser-verification",
        "cf_chl_opt", "id=\"challenge-form\"", "id=\"cf-challenge-running\"",
        "challenges.cloudflare.com/turnstile",
    ]

    /// Titles of challenge pages, matched only on blocked-looking responses.
    private static let titleMarkers = [
        "<title>Just a moment...</title>", "<title>Attention Required! | Cloudflare</title>",
        "<title>请稍候…</title>", "<title>DDoS-Guard</title>",
    ]

    public static func isChallenge(statusCode: Int, headers: [String: String], body: String) -> Bool {
        if headers.contains(where: { $0.key.caseInsensitiveCompare("cf-mitigated") == .orderedSame && $0.value.lowercased() == "challenge" }) {
            return true
        }
        // Challenge pages are small; a long real page that merely links the challenge script
        // (some sites embed Turnstile in a comment form) is not one.
        guard body.count < 60_000 else { return false }
        if [403, 429, 503].contains(statusCode) {
            if bodyMarkers.contains(where: { body.contains($0) }) { return true }
            if titleMarkers.contains(where: { body.range(of: $0, options: .caseInsensitive) != nil }) { return true }
        }
        return isChallengePage(body)
    }

    /// A rendered page (from a browser) that is still the challenge itself.
    public static func isChallengePage(_ html: String) -> Bool {
        guard html.count < 60_000 else { return false }
        return html.contains("window._cf_chl_opt") || html.contains("cf-browser-verification")
            || html.range(of: "<title>Just a moment...</title>", options: .caseInsensitive) != nil
    }

    /// JS that is `true` while a browser shows a challenge page (Legado checks the same global).
    public static let challengeProbeScript =
        "!!(window._cf_chl_opt || document.getElementById('challenge-form') || document.getElementById('cf-challenge-running') || /^(Just a moment|Attention Required)/.test(document.title))"
}
