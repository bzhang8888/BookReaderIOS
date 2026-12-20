import XCTest
@testable import NetworkClient

final class HumanVerificationTests: XCTestCase {
    private let cloudflarePage = """
    <!DOCTYPE html><html lang="en-US"><head><title>Just a moment...</title></head><body>
    <script>(function(){window._cf_chl_opt={cvId: '3'};})();</script>
    <script src="/cdn-cgi/challenge-platform/h/g/orchestrate/chl_page/v1"></script></body></html>
    """

    func testCloudflareChallengePage() {
        XCTAssertTrue(HumanVerification.isChallenge(statusCode: 403, headers: [:], body: cloudflarePage))
        XCTAssertTrue(HumanVerification.isChallenge(statusCode: 503, headers: [:], body: "<html><head><title>Just a moment...</title></head></html>"))
        XCTAssertTrue(HumanVerification.isChallenge(statusCode: 200, headers: [:], body: cloudflarePage))
        XCTAssertTrue(HumanVerification.isChallenge(statusCode: 403, headers: ["Cf-Mitigated": "challenge"], body: ""))
        XCTAssertTrue(HumanVerification.isChallengePage(cloudflarePage))
    }

    func testOrdinaryPagesAreNotChallenges() {
        XCTAssertFalse(HumanVerification.isChallenge(statusCode: 200, headers: [:], body: "<html><title>第一章</title><p>正文</p></html>"))
        XCTAssertFalse(HumanVerification.isChallenge(statusCode: 403, headers: [:], body: "<html><title>Forbidden</title></html>"))
        XCTAssertFalse(HumanVerification.isChallenge(statusCode: 404, headers: ["Server": "cloudflare"], body: "Not Found"))
        // A big real page that merely embeds Turnstile in a comment form.
        let big = String(repeating: "<p>正文内容</p>", count: 8000) + "<script src='https://challenges.cloudflare.com/turnstile/v0/api.js'></script>"
        XCTAssertFalse(HumanVerification.isChallenge(statusCode: 200, headers: [:], body: big))
    }

    func testErrorCarriesURLAndUserAgent() {
        let request = HTTPRequest(url: "https://x.com/1", headers: ["user-agent": "UA/1"])
        XCTAssertEqual(request.userAgent, "UA/1")
        let error = HTTPClientError.humanVerificationRequired(url: request.url, userAgent: request.userAgent)
        XCTAssertTrue(error.description.contains("人机验证"))
    }
}
