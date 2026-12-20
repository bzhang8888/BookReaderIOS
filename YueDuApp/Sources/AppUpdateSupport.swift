import SwiftUI
import BookSourceModel
import NetworkClient

/// In-app update check against CI's AltStore source (`AppUpdateCheck.sourceURL`). 拾光 runs
/// inside LiveContainer, whose Sources tab doesn't notice new versions of installed apps, so the
/// app checks for itself and hands the IPA to LiveContainer's install deep link.
enum AppUpdateService {
    static let autoCheckKey = "appUpdate.autoCheck"
    static let lastCheckKey = "appUpdate.lastCheck"
    static let ignoredVersionKey = "appUpdate.ignoredVersion"

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// This build's own source: 稳定版 checks `latest/apps.json`, 测试版 `beta/apps.json` (set at
    /// build time, see project.yml).
    static var sourceURL: String {
        let configured = (Bundle.main.object(forInfoDictionaryKey: "YueDuUpdateSourceURL") as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        return configured.hasPrefix("http") ? configured : AppUpdateCheck.sourceURL
    }

    static var isAutoCheckEnabled: Bool {
        UserDefaults.standard.object(forKey: autoCheckKey) as? Bool ?? true
    }

    /// The newer version on offer, or `nil` when this build is already the newest.
    static func check(httpClient: HTTPClient) async throws -> AppUpdateInfo? {
        let response = try await httpClient.fetch(HTTPRequest(url: sourceURL, timeout: 20))
        let data = response.rawBody ?? Data(response.body.utf8)
        let update = try AppUpdateCheck.availableUpdate(
            inSource: data, bundleIdentifier: Bundle.main.bundleIdentifier, currentVersion: currentVersion
        )
        UserDefaults.standard.set(Date(), forKey: lastCheckKey)
        return update
    }

    /// Launch-time check: at most every 12 hours, silent on failure, and skipping a version the
    /// user chose to ignore.
    static func automaticCheck(httpClient: HTTPClient) async -> AppUpdateInfo? {
        guard isAutoCheckEnabled else { return nil }
        let lastCheck = UserDefaults.standard.object(forKey: lastCheckKey) as? Date
        guard AppUpdateCheck.shouldAutoCheck(lastCheck: lastCheck, now: Date()) else { return nil }
        guard let update = try? await check(httpClient: httpClient) else { return nil }
        if update.version == UserDefaults.standard.string(forKey: ignoredVersionKey) { return nil }
        return update
    }
}

/// The "发现新版本" alert: install through LiveContainer (falls back to opening the IPA link when
/// LiveContainer isn't there to take the deep link), open the IPA in Safari, or ignore it.
struct AppUpdateAlert: ViewModifier {
    @Binding var update: AppUpdateInfo?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.alert(
            "发现新版本",
            isPresented: Binding(get: { update != nil }, set: { if !$0 { update = nil } }),
            presenting: update
        ) { info in
            Button("用 LiveContainer 更新") { install(info) }
            Button("下载安装包") { openURL(info.downloadURL) }
            Button("忽略此版本") {
                UserDefaults.standard.set(info.version, forKey: AppUpdateService.ignoredVersionKey)
            }
            Button("稍后", role: .cancel) {}
        } message: { info in
            Text(message(for: info))
        }
    }

    private func message(for info: AppUpdateInfo) -> String {
        var lines = ["拾光 \(info.version)（当前 \(AppUpdateService.currentVersion)）"]
        if let notes = info.notes, !notes.isEmpty { lines.append(notes) }
        lines.append("LiveContainer 会下载新版并替换当前版本。")
        return lines.joined(separator: "\n")
    }

    private func install(_ info: AppUpdateInfo) {
        guard let deepLink = AppUpdateCheck.liveContainerInstallURL(for: info.downloadURL) else {
            openURL(info.downloadURL)
            return
        }
        openURL(deepLink) { accepted in
            if !accepted { openURL(info.downloadURL) }
        }
    }
}

extension View {
    func appUpdateAlert(_ update: Binding<AppUpdateInfo?>) -> some View {
        modifier(AppUpdateAlert(update: update))
    }
}
