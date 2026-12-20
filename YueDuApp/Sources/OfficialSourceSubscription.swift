import SwiftUI
import CryptoKit
import BookSourceModel
import Persistence
import NetworkClient

/// The 拾光官方书源 subscription: subscribers get the official list merged into their sources,
/// and every later update to the list (published by CI to `OfficialSourceSync.remoteURL`) is
/// picked up automatically at launch -- no app update needed. The copy bundled in the app is
/// the fallback when the network is unavailable.
enum OfficialSourceService {
    static let subscribedKey = "officialSources.subscribed"
    static let lastCheckKey = "officialSources.lastCheck"
    static let lastSyncKey = "officialSources.lastSync"
    static let countKey = "officialSources.count"
    static let includeAdultKey = "officialSources.includeAdult"
    private static let officialURLsKey = "officialSources.urls"
    private static let dismissedKey = "officialSources.dismissed"
    private static let appliedHashKey = "officialSources.appliedHash"

    struct Outcome {
        var inserted: Int
        var updated: Int
        var removed: Int
        var total: Int
        var fromBundle: Bool
        var unchanged: Bool

        var message: String {
            if unchanged { return "官方书源已是最新（\(total) 个）" }
            var parts: [String] = []
            if inserted > 0 { parts.append("新增 \(inserted) 个") }
            if updated > 0 { parts.append("更新 \(updated) 个") }
            if removed > 0 { parts.append("移除 \(removed) 个失效的") }
            let summary = parts.isEmpty ? "没有变化" : parts.joined(separator: "，")
            return "官方书源：\(summary)，共 \(total) 个" + (fromBundle ? "\n（暂时连不上更新服务器，用的是 App 内置的版本）" : "")
        }
    }

    private static var defaults: UserDefaults { .standard }
    static var isSubscribed: Bool { defaults.bool(forKey: subscribedKey) }

    /// The latest list: online first, the bundled copy when that fails or looks wrong (a broken
    /// download must never wipe out someone's sources).
    private static func latestList(httpClient: any HTTPClient) async throws -> (data: Data, sources: [BookSource], fromBundle: Bool) {
        if let response = try? await httpClient.fetch(HTTPRequest(url: OfficialSourceSync.remoteURL, timeout: 30)),
           response.statusCode == 200 {
            let data = response.rawBody ?? Data(response.body.utf8)
            if let sources = try? BookSourceImportDecoder.decode(from: data), sources.count >= 100 {
                return (data, sources, false)
            }
        }
        guard let url = Bundle.main.url(forResource: "OfficialBookSources", withExtension: "json") else {
            throw OfficialBookSources.LoadError.missing
        }
        let data = try Data(contentsOf: url)
        return (data, try BookSourceImportDecoder.decode(from: data), true)
    }

    /// Fetches the list and merges it in. Unless `force`, an unchanged list (same bytes, same
    /// 🔞 setting) is skipped.
    static func sync(env: AppEnvironment, force: Bool) async throws -> Outcome {
        let includeAdult = defaults.bool(forKey: includeAdultKey)
        let latest = try await latestList(httpClient: env.httpClient)
        defaults.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        let hash = SHA256.hash(data: latest.data + Data([includeAdult ? 1 : 0])).map { String(format: "%02x", $0) }.joined()
        if !force, hash == defaults.string(forKey: appliedHashKey) {
            return Outcome(inserted: 0, updated: 0, removed: 0, total: defaults.integer(forKey: countKey), fromBundle: latest.fromBundle, unchanged: true)
        }
        let result = try await env.bookSourceStore.applyOfficialSources(
            latest.sources,
            previousOfficial: Set(defaults.stringArray(forKey: officialURLsKey) ?? []),
            dismissed: Set(defaults.stringArray(forKey: dismissedKey) ?? []),
            includeAdult: includeAdult
        )
        defaults.set(Array(result.officialURLs), forKey: officialURLsKey)
        defaults.set(Array(result.dismissedURLs), forKey: dismissedKey)
        defaults.set(result.officialURLs.count, forKey: countKey)
        defaults.set(Date().timeIntervalSince1970, forKey: lastSyncKey)
        defaults.set(hash, forKey: appliedHashKey)
        return Outcome(
            inserted: result.inserted, updated: result.updated, removed: result.removed,
            total: result.officialURLs.count, fromBundle: latest.fromBundle, unchanged: false
        )
    }

    /// The launch-time check for subscribers (at most every few hours).
    static func automaticSync(env: AppEnvironment) async -> Outcome? {
        guard isSubscribed else { return nil }
        let last = defaults.double(forKey: lastCheckKey)
        guard OfficialSourceSync.shouldAutoCheck(lastCheck: last > 0 ? Date(timeIntervalSince1970: last) : nil) else { return nil }
        return try? await sync(env: env, force: false)
    }

    /// Stops following the list; with `removeSources`, the official sources go too (the user's
    /// own sources stay).
    static func unsubscribe(env: AppEnvironment, removeSources: Bool) async throws {
        if removeSources {
            _ = try await env.bookSourceStore.applyOfficialSources(
                [], previousOfficial: Set(defaults.stringArray(forKey: officialURLsKey) ?? []),
                dismissed: [], includeAdult: false
            )
        }
        for key in [subscribedKey, officialURLsKey, dismissedKey, appliedHashKey, countKey, lastSyncKey, lastCheckKey] {
            defaults.removeObject(forKey: key)
        }
    }
}

/// The 官方书源 card shown at the top of the 订阅 tab and in 书源订阅.
struct OfficialSourceCard: View {
    @EnvironmentObject private var env: AppEnvironment
    @AppStorage(OfficialSourceService.subscribedKey) private var subscribed = false
    @AppStorage(OfficialSourceService.lastSyncKey) private var lastSync: Double = 0
    @AppStorage(OfficialSourceService.countKey) private var count = 0
    @AppStorage(OfficialSourceService.includeAdultKey) private var includeAdult = false
    @State private var isWorking = false
    @State private var message: String?
    @State private var isConfirmingUnsubscribe = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("拾光官方书源").font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isWorking {
                    ProgressView()
                } else if subscribed {
                    Menu {
                        Button("立即更新", systemImage: "arrow.clockwise") { run(force: true) }
                        Button("取消订阅", systemImage: "xmark.circle", role: .destructive) { isConfirmingUnsubscribe = true }
                    } label: {
                        Label("已订阅", systemImage: "checkmark")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("订阅") {
                        subscribed = true
                        run(force: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            if subscribed {
                Toggle("包含成人内容（🔞）书源", isOn: $includeAdult)
                    .font(.subheadline)
                    .disabled(isWorking)
                    .onChange(of: includeAdult) { _, _ in run(force: true) }
            }
        }
        .padding(.vertical, 4)
        .alert("官方书源", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .confirmationDialog("取消订阅官方书源？", isPresented: $isConfirmingUnsubscribe, titleVisibility: .visible) {
            Button("取消订阅并删除官方书源", role: .destructive) { unsubscribe(removeSources: true) }
            Button("只取消订阅，保留书源") { unsubscribe(removeSources: false) }
        } message: {
            Text("取消后不会再自动更新。你自己添加的书源不受影响。")
        }
    }

    private var subtitle: String {
        guard subscribed else { return "每个都实测能搜索和阅读，订阅后自动跟随更新" }
        guard lastSync > 0 else { return "正在同步…" }
        let date = Date(timeIntervalSince1970: lastSync).formatted(.relative(presentation: .named))
        return "\(count) 个书源 · \(date)同步 · 自动更新"
    }

    private func run(force: Bool) {
        isWorking = true
        Task {
            do {
                message = try await OfficialSourceService.sync(env: env, force: force).message
            } catch {
                message = "同步失败: \(error)"
            }
            isWorking = false
        }
    }

    private func unsubscribe(removeSources: Bool) {
        isWorking = true
        Task {
            do {
                try await OfficialSourceService.unsubscribe(env: env, removeSources: removeSources)
                subscribed = false
                message = removeSources ? "已取消订阅，并删除了官方书源" : "已取消订阅，书源保留"
            } catch {
                message = "操作失败: \(error)"
            }
            isWorking = false
        }
    }
}
