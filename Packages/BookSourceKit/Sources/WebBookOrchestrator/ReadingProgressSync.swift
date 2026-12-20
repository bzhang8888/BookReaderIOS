import Foundation
import NetworkClient

/// Legado's `BookProgress`, saved as `bookProgress/{书名}_{作者}.json` in the WebDAV folder -- the same
/// file names and JSON fields, so 拾光 and Legado pointed at the same folder share reading positions.
public struct WebDAVBookProgress: Codable, Equatable, Sendable {
    public var name: String
    public var author: String
    public var durChapterIndex: Int
    /// Character (UTF-16) position in the chapter's text.
    public var durChapterPos: Int
    /// Milliseconds since 1970.
    public var durChapterTime: Int64
    public var durChapterTitle: String?

    public init(
        name: String, author: String, durChapterIndex: Int, durChapterPos: Int, durChapterTime: Int64, durChapterTitle: String?
    ) {
        self.name = name
        self.author = author
        self.durChapterIndex = durChapterIndex
        self.durChapterPos = durChapterPos
        self.durChapterTime = durChapterTime
        self.durChapterTitle = durChapterTitle
    }

    public init(name: String, author: String, chapterIndex: Int, characterOffset: Int, chapterTitle: String?, at date: Date) {
        self.init(
            name: name, author: author, durChapterIndex: chapterIndex, durChapterPos: max(characterOffset, 0),
            durChapterTime: Int64((date.timeIntervalSince1970 * 1000).rounded()), durChapterTitle: chapterTitle
        )
    }

    /// Whether this is further on than chapter `chapterIndex` at `offset` (Legado's comparison).
    public func isAhead(ofChapter chapterIndex: Int, offset: Int) -> Bool {
        durChapterIndex > chapterIndex || (durChapterIndex == chapterIndex && durChapterPos > offset)
    }
}

/// One shelf book, for checking all of them against the WebDAV folder at once.
public struct ProgressSyncBook: Equatable, Sendable {
    public let key: String
    public let name: String
    public let author: String
    public let chapterIndex: Int
    public let offset: Int

    public init(key: String, name: String, author: String, chapterIndex: Int, offset: Int) {
        self.key = key
        self.name = name
        self.author = author
        self.chapterIndex = chapterIndex
        self.offset = offset
    }
}

/// WebDAV 同步阅读进度 (Legado's `syncBookProgress`, on by default there): opening a book takes over a
/// position saved further on from another device, leaving the reader uploads this one.
public enum ReadingProgressSync {
    /// UserDefaults switch; missing means on, like Legado.
    public static let enabledKey = "webdav.syncBookProgress"
    public static let directory = "bookProgress/"

    /// Legado's `getProgressFileName`: `{书名}_{作者}` with `\ / : * ? " < > |` turned into `_`.
    public static func fileName(name: String, author: String) -> String {
        let illegal = CharacterSet(charactersIn: "\\/:*?\"<>|")
        let base = "\(name)_\(author)".unicodeScalars.map { illegal.contains($0) ? "_" : String($0) }.joined()
        return base + ".json"
    }

    public static func path(name: String, author: String) -> String {
        directory + fileName(name: name, author: author)
    }

    /// The saved progress; nil when there is none or it can't be read.
    public static func download(_ client: WebDAVClient, name: String, author: String) async -> WebDAVBookProgress? {
        guard let text = try? await client.download(path: path(name: name, author: author)) else { return nil }
        return try? JSONDecoder().decode(WebDAVBookProgress.self, from: Data(text.utf8))
    }

    /// Uploads, creating `bookProgress/` the first time it's missing.
    public static func upload(_ progress: WebDAVBookProgress, with client: WebDAVClient) async throws {
        let json = String(data: try JSONEncoder().encode(progress), encoding: .utf8) ?? "{}"
        let target = path(name: progress.name, author: progress.author)
        do {
            try await client.upload(path: target, content: json)
        } catch WebDAVClientError.unexpectedStatus(let status) where status == 404 || status == 409 {
            try await client.makeDirectoryIfNeeded(path: directory)
            try await client.upload(path: target, content: json)
        }
    }

    /// For 同步全部: the books whose saved progress is further on than here, by `key`. Only files
    /// that exist in `bookProgress/` are downloaded; no such folder yet just means nothing to take
    /// over, while any other failure (offline, wrong password) is thrown.
    public static func newerProgress(for books: [ProgressSyncBook], client: WebDAVClient) async throws -> [String: WebDAVBookProgress] {
        let items: [WebDAVItem]
        do {
            items = try await client.listDirectory(path: directory)
        } catch WebDAVClientError.unexpectedStatus(404) {
            return [:]
        }
        let present = Set(items.filter { !$0.isDirectory }.map(\.name))
        let candidates = books.filter { present.contains(fileName(name: $0.name, author: $0.author)) }
        var result: [String: WebDAVBookProgress] = [:]
        for start in stride(from: 0, to: candidates.count, by: 4) {
            let batch = Array(candidates[start..<min(start + 4, candidates.count)])
            let found = await withTaskGroup(of: (String, WebDAVBookProgress?).self) { group in
                for book in batch {
                    group.addTask { (book.key, await download(client, name: book.name, author: book.author)) }
                }
                var pairs: [(String, WebDAVBookProgress?)] = []
                for await pair in group { pairs.append(pair) }
                return pairs
            }
            for (key, progress) in found {
                guard let progress, let book = batch.first(where: { $0.key == key }),
                      progress.isAhead(ofChapter: book.chapterIndex, offset: book.offset) else { continue }
                result[key] = progress
            }
        }
        return result
    }
}
