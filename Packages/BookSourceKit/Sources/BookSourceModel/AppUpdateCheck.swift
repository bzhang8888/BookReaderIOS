import Foundation

/// One installable version advertised by an AltStore-style source (the same `apps.json` CI
/// publishes to the `latest` release for AltStore / SideStore / LiveContainer).
public struct AppUpdateInfo: Equatable, Sendable {
    public var version: String
    public var buildVersion: String?
    public var date: String?
    public var notes: String?
    public var downloadURL: URL

    public init(version: String, buildVersion: String? = nil, date: String? = nil, notes: String? = nil, downloadURL: URL) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.notes = notes
        self.downloadURL = downloadURL
    }
}

/// Pure logic behind 拾光's in-app "检查更新": pick the newest version out of the AltStore source
/// and decide whether it's newer than the running build. The app runs inside LiveContainer,
/// which has no update detection for its own Sources, so the app checks for itself and hands the
/// IPA to LiveContainer's `livecontainer://install?url=` deep link.
public enum AppUpdateCheck {
    public static let sourceURL = "https://github.com/bzhang8888/BookReaderIOS/releases/download/latest/apps.json"

    public enum DecodeError: Error, Equatable {
        case appNotFound
    }

    private struct Source: Decodable {
        var apps: [App]
    }

    private struct App: Decodable {
        var bundleIdentifier: String?
        var versions: [Version]?
        // Pre-2.0 AltStore sources put a single version's fields directly on the app.
        var version: String?
        var versionDate: String?
        var versionDescription: String?
        var downloadURL: String?
    }

    private struct Version: Decodable {
        var version: String
        var buildVersion: String?
        var date: String?
        var localizedDescription: String?
        var downloadURL: String
    }

    /// The newest version the source lists for this app, or `nil` when the app's entry has no
    /// usable version. Signed installs append a team-ID suffix to the bundle ID
    /// (`com.x.yuedu.ABCDE12345`), so a prefix match counts; a single-app source is used as-is.
    public static func latestVersion(inSource data: Data, bundleIdentifier: String?) throws -> AppUpdateInfo? {
        let source = try JSONDecoder().decode(Source.self, from: data)
        guard let app = matchingApp(in: source.apps, bundleIdentifier: bundleIdentifier) else {
            throw DecodeError.appNotFound
        }
        var candidates: [AppUpdateInfo] = (app.versions ?? []).compactMap { version in
            guard let url = URL(string: version.downloadURL) else { return nil }
            return AppUpdateInfo(
                version: version.version, buildVersion: version.buildVersion, date: version.date,
                notes: version.localizedDescription, downloadURL: url
            )
        }
        if candidates.isEmpty, let version = app.version, let urlString = app.downloadURL, let url = URL(string: urlString) {
            candidates.append(AppUpdateInfo(version: version, date: app.versionDate, notes: app.versionDescription, downloadURL: url))
        }
        return candidates.max { compareVersions($0.version, $1.version) == .orderedAscending }
    }

    /// The source's newest version when it is strictly newer than `currentVersion`, else `nil`.
    public static func availableUpdate(inSource data: Data, bundleIdentifier: String?, currentVersion: String) throws -> AppUpdateInfo? {
        guard let latest = try latestVersion(inSource: data, bundleIdentifier: bundleIdentifier) else { return nil }
        return compareVersions(latest.version, currentVersion) == .orderedDescending ? latest : nil
    }

    /// Numeric, component-wise comparison ("0.1.10" > "0.1.9"; "1.2" == "1.2.0"). Non-numeric
    /// parts of a component (e.g. "3b") count only their leading digits.
    public static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = components(of: lhs)
        let right = components(of: rhs)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// `livecontainer://install?url=<ipa>`: LiveContainer downloads the IPA and replaces the
    /// installed copy in place (keeping its data). The whole IPA URL is percent-encoded so its own
    /// `?`/`&`/`=` can't be mistaken for the deep link's query.
    public static func liveContainerInstallURL(for ipaURL: URL) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = ipaURL.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "livecontainer://install?url=\(encoded)")
    }

    /// Automatic checks run at most once per `interval` (default 12 hours); a clock that moved
    /// backwards also allows a check rather than suppressing it until it catches up.
    public static func shouldAutoCheck(lastCheck: Date?, now: Date, interval: TimeInterval = 12 * 60 * 60) -> Bool {
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        return elapsed < 0 || elapsed >= interval
    }

    private static func matchingApp(in apps: [App], bundleIdentifier: String?) -> App? {
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            if let exact = apps.first(where: { $0.bundleIdentifier == bundleIdentifier }) { return exact }
            if let prefixed = apps.first(where: { app in
                guard let id = app.bundleIdentifier, !id.isEmpty else { return false }
                return bundleIdentifier.hasPrefix(id + ".")
            }) { return prefixed }
        }
        return apps.count == 1 ? apps[0] : nil
    }

    private static func components(of version: String) -> [Int] {
        version.trimmingCharacters(in: .whitespaces)
            .split(separator: ".", omittingEmptySubsequences: false)
            .map { part in Int(part.prefix(while: \.isNumber)) ?? 0 }
    }
}
