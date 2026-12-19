import XCTest
@testable import BookSourceModel

final class AppUpdateCheckTests: XCTestCase {
    /// Same shape CI writes in build-unsigned.yml.
    private func source(versions: [(String, String)], bundleId: String = "com.bzhang8888.yuedu") -> Data {
        let versionsJSON = versions.map { version, url in
            """
            {"version": "\(version)", "buildVersion": "\(version.split(separator: ".").last!)",
             "date": "2026-12-19T07:54:30Z", "localizedDescription": "自动构建版本",
             "downloadURL": "\(url)", "size": 5295814}
            """
        }.joined(separator: ",")
        return Data("""
        {"name": "拾光 更新源", "apps": [{"name": "拾光", "bundleIdentifier": "\(bundleId)",
          "developerName": "bzhang8888", "versions": [\(versionsJSON)]}]}
        """.utf8)
    }

    func testPicksNewestVersionRegardlessOfOrder() throws {
        let data = source(versions: [
            ("0.1.9", "https://example.com/9.ipa"),
            ("0.1.195", "https://example.com/195.ipa"),
            ("0.1.20", "https://example.com/20.ipa"),
        ])
        let latest = try XCTUnwrap(AppUpdateCheck.latestVersion(inSource: data, bundleIdentifier: "com.bzhang8888.yuedu"))
        XCTAssertEqual(latest.version, "0.1.195")
        XCTAssertEqual(latest.buildVersion, "195")
        XCTAssertEqual(latest.downloadURL.absoluteString, "https://example.com/195.ipa")
        XCTAssertEqual(latest.notes, "自动构建版本")
    }

    func testAvailableUpdateOnlyWhenStrictlyNewer() throws {
        let data = source(versions: [("0.1.195", "https://example.com/195.ipa")])
        XCTAssertEqual(try AppUpdateCheck.availableUpdate(inSource: data, bundleIdentifier: nil, currentVersion: "0.1.190")?.version, "0.1.195")
        XCTAssertNil(try AppUpdateCheck.availableUpdate(inSource: data, bundleIdentifier: nil, currentVersion: "0.1.195"))
        XCTAssertNil(try AppUpdateCheck.availableUpdate(inSource: data, bundleIdentifier: nil, currentVersion: "0.2.0"))
    }

    func testSignedBundleIdSuffixStillMatches() throws {
        let data = Data("""
        {"apps": [
          {"bundleIdentifier": "com.other.app", "versions": [{"version": "9.9", "downloadURL": "https://example.com/other.ipa"}]},
          {"bundleIdentifier": "com.bzhang8888.yuedu", "versions": [{"version": "0.1.5", "downloadURL": "https://example.com/5.ipa"}]}
        ]}
        """.utf8)
        let latest = try AppUpdateCheck.latestVersion(inSource: data, bundleIdentifier: "com.bzhang8888.yuedu.ABCDE12345")
        XCTAssertEqual(latest?.version, "0.1.5")
        XCTAssertThrowsError(try AppUpdateCheck.latestVersion(inSource: data, bundleIdentifier: "com.unknown")) { error in
            XCTAssertEqual(error as? AppUpdateCheck.DecodeError, .appNotFound)
        }
    }

    func testSingleAppSourceUsedWhenBundleIdDiffers() throws {
        let data = source(versions: [("0.1.3", "https://example.com/3.ipa")], bundleId: "com.bzhang88.yuedu")
        XCTAssertEqual(try AppUpdateCheck.latestVersion(inSource: data, bundleIdentifier: "com.livecontainer.guest")?.version, "0.1.3")
    }

    func testLegacyTopLevelVersionFields() throws {
        let data = Data("""
        {"apps": [{"bundleIdentifier": "a.b", "version": "1.2", "versionDate": "2020-01-01",
          "versionDescription": "旧格式", "downloadURL": "https://example.com/old.ipa"}]}
        """.utf8)
        let latest = try XCTUnwrap(AppUpdateCheck.latestVersion(inSource: data, bundleIdentifier: "a.b"))
        XCTAssertEqual(latest.version, "1.2")
        XCTAssertEqual(latest.notes, "旧格式")
    }

    func testNoUsableVersionReturnsNil() throws {
        let data = Data(#"{"apps": [{"bundleIdentifier": "a.b", "versions": []}]}"#.utf8)
        XCTAssertNil(try AppUpdateCheck.latestVersion(inSource: data, bundleIdentifier: "a.b"))
    }

    func testMalformedSourceThrows() {
        XCTAssertThrowsError(try AppUpdateCheck.latestVersion(inSource: Data("<html>".utf8), bundleIdentifier: nil))
    }

    func testCompareVersions() {
        XCTAssertEqual(AppUpdateCheck.compareVersions("0.1.10", "0.1.9"), .orderedDescending)
        XCTAssertEqual(AppUpdateCheck.compareVersions("0.1.9", "0.1.10"), .orderedAscending)
        XCTAssertEqual(AppUpdateCheck.compareVersions("1.2", "1.2.0"), .orderedSame)
        XCTAssertEqual(AppUpdateCheck.compareVersions("1.3b", "1.3"), .orderedSame)
        XCTAssertEqual(AppUpdateCheck.compareVersions(" 2.0 ", "1.99.99"), .orderedDescending)
    }

    func testLiveContainerInstallURLEncodesWholeIpaURL() throws {
        let ipa = try XCTUnwrap(URL(string: "https://github.com/bzhang8888/BookReaderIOS/releases/download/latest/YueDu-0.1.195.ipa?x=1&y=2"))
        let url = try XCTUnwrap(AppUpdateCheck.liveContainerInstallURL(for: ipa))
        XCTAssertEqual(url.scheme, "livecontainer")
        XCTAssertEqual(url.host, "install")
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.count, 1)
        XCTAssertEqual(components.queryItems?.first?.name, "url")
        XCTAssertEqual(components.queryItems?.first?.value, ipa.absoluteString)
    }

    func testShouldAutoCheck() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(AppUpdateCheck.shouldAutoCheck(lastCheck: nil, now: now))
        XCTAssertFalse(AppUpdateCheck.shouldAutoCheck(lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(AppUpdateCheck.shouldAutoCheck(lastCheck: now.addingTimeInterval(-13 * 3600), now: now))
        XCTAssertTrue(AppUpdateCheck.shouldAutoCheck(lastCheck: now.addingTimeInterval(3600), now: now))
    }
}
