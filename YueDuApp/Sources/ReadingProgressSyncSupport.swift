import Foundation
import NetworkClient
import WebBookOrchestrator
import Persistence

/// The WebDAV folder set up in 备份与同步, for anything besides backups that talks to it.
enum WebDAVSettings {
    static let baseURLKey = "webdav.baseURL"
    static let usernameKey = "webdav.username"
    static let passwordKey = "webdav.password"

    static func client(httpClient: any HTTPClient) -> WebDAVClient? {
        let base = (UserDefaults.standard.string(forKey: baseURLKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return nil }
        return WebDAVClient(httpClient: httpClient, config: WebDAVConfig(
            baseURL: base, username: UserDefaults.standard.string(forKey: usernameKey) ?? "",
            password: KeychainStore.get(passwordKey) ?? ""
        ))
    }

    /// The client when 同步阅读进度 is on (it is unless switched off) and a folder is set up.
    static func progressClient(httpClient: any HTTPClient) -> WebDAVClient? {
        let enabled = UserDefaults.standard.object(forKey: ReadingProgressSync.enabledKey) as? Bool ?? true
        return enabled ? client(httpClient: httpClient) : nil
    }
}

/// WebDAV 同步阅读进度 on the app side (see `ReadingProgressSync`).
enum ReadingProgressCloud {
    /// Best effort: a failed upload just means the next one carries the position.
    static func upload(_ progress: WebDAVBookProgress, httpClient: any HTTPClient) {
        guard let client = WebDAVSettings.progressClient(httpClient: httpClient) else { return }
        Task { try? await ReadingProgressSync.upload(progress, with: client) }
    }

    /// Shelf books whose position saved elsewhere is further on take it over (同步全部 / launch).
    /// Returns how many changed.
    static func pullAll(shelfStore: ShelfStore, httpClient: any HTTPClient) async throws -> Int {
        guard let client = WebDAVSettings.progressClient(httpClient: httpClient) else { return 0 }
        let books = ((try? await shelfStore.all()) ?? []).filter { !$0.isLocal }
        let inputs = books.map {
            ProgressSyncBook(
                key: $0.bookUrl, name: $0.name, author: $0.author ?? "",
                chapterIndex: $0.lastReadChapterIndex ?? 0, offset: $0.lastReadCharacterOffset ?? 0
            )
        }
        let newer = try await ReadingProgressSync.newerProgress(for: inputs, client: client)
        for (bookUrl, progress) in newer {
            try? await shelfStore.updateProgress(
                bookUrl: bookUrl, chapterIndex: progress.durChapterIndex, chapterTitle: progress.durChapterTitle,
                characterOffset: progress.durChapterPos
            )
        }
        return newer.count
    }
}
