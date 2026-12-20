import Foundation
import BookSourceModel
import WebBookOrchestrator

/// What an Android 「阅读」(Legado) backup ZIP holds, already turned into this app's models.
public struct LegadoBackupContents {
    public var bookSources: [BookSource] = []
    public var shelf: [ShelfBook] = []
    public var shelfGroups: [String] = []
    public var bookmarks: [Bookmark] = []
    public var replaceRules: [ReplaceRule] = []
    public var rssSources: [RssSource] = []
    public var txtSplitRules: [TxtSplitRule] = []
    public var dictRules: [DictRule] = []
    public var httpTTSEngines: [HttpTTSEngine] = []
    public var readingTime: [ReadingTimeEntry] = []
    /// Local books on the Android shelf (their files aren't in the backup) and bookmarks of books
    /// that aren't on the imported shelf -- left out, but counted so the user is told.
    public var skippedLocalBooks = 0
    public var skippedBookmarks = 0

    public var isEmpty: Bool {
        bookSources.isEmpty && shelf.isEmpty && bookmarks.isEmpty && replaceRules.isEmpty && rssSources.isEmpty
            && txtSplitRules.isEmpty && dictRules.isEmpty && httpTTSEngines.isEmpty && readingTime.isEmpty
    }
}

/// 导入安卓「阅读」的备份: Legado's `backup*.zip` (what its 备份 writes locally or to WebDAV) --
/// `bookshelf.json` (书架带进度), `bookGroup.json`, `bookmark.json`, `bookSource.json`,
/// `replaceRule.json`, `rssSources.json`, `txtTocRule.json`, `dictRule.json`, `httpTTS.json`,
/// `readRecord.json`. Field names confirmed against Legado_Max's entities; anything else in the ZIP
/// (its own settings, themes, ...) is ignored.
public enum LegadoBackupImporter {
    public enum ImportError: Error, Equatable {
        /// A ZIP, but none of Legado's backup files are in it.
        case notALegadoBackup
    }

    static let knownFiles: Set<String> = [
        "bookshelf.json", "bookGroup.json", "bookmark.json", "bookSource.json", "replaceRule.json",
        "rssSources.json", "txtTocRule.json", "dictRule.json", "httpTTS.json", "readRecord.json",
    ]

    public static func read(_ zipData: Data, timeZone: TimeZone = .current) throws -> LegadoBackupContents {
        let zip = try ZipReader(data: zipData)
        // Legado writes them at the top level; tolerate a folder around them.
        var files: [String: Data] = [:]
        for entry in zip.entries {
            let name = entry.name.split(separator: "/").last.map(String.init) ?? entry.name
            guard knownFiles.contains(name), files[name] == nil, let data = try? zip.data(for: entry.name) else { continue }
            files[name] = data
        }
        guard !files.isEmpty else { throw ImportError.notALegadoBackup }

        var contents = LegadoBackupContents()
        if let data = files["bookSource.json"] {
            contents.bookSources = (try? BookSourceImportDecoder.decode(from: data)) ?? []
        }
        if let data = files["rssSources.json"] {
            contents.rssSources = (try? LegadoImportDecoding.decodeArrayOrSingle(RssSource.self, from: data)) ?? []
        }
        if let data = files["dictRule.json"] {
            contents.dictRules = (try? LegadoImportDecoding.decodeArrayOrSingle(DictRule.self, from: data)) ?? []
        }
        if let data = files["replaceRule.json"] {
            contents.replaceRules = ((try? LegadoImportDecoding.decodeArrayOrSingle(LegadoReplaceRuleImport.self, from: data)) ?? [])
                .map { $0.toReplaceRule() }
        }
        if let data = files["txtTocRule.json"] {
            contents.txtSplitRules = ((try? LegadoImportDecoding.decodeArrayOrSingle(LegadoTxtTocRuleImport.self, from: data)) ?? [])
                .map { $0.toTxtSplitRule() }
        }
        if let data = files["httpTTS.json"] {
            contents.httpTTSEngines = (decodeList(LegadoHttpTTS.self, data)).compactMap { $0.toEngine() }
        }

        let groups = decodeList(LegadoBookGroup.self, files["bookGroup.json"])
            .filter { $0.groupId > 0 && !($0.groupName ?? "").isEmpty }
        contents.shelfGroups = groups.sorted { ($0.order ?? 0, $0.groupId) < ($1.order ?? 0, $1.groupId) }.compactMap(\.groupName)

        for book in decodeList(LegadoBook.self, files["bookshelf.json"]) {
            if let shelfBook = book.toShelfBook(groups: groups) {
                contents.shelf.append(shelfBook)
            } else {
                contents.skippedLocalBooks += 1
            }
        }

        let shelfByKey = Dictionary(
            contents.shelf.map { (ReadingTimeEntry.bookKey(name: $0.name, author: $0.author ?? ""), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for mark in decodeList(LegadoBookmark.self, files["bookmark.json"]) {
            guard let book = shelfByKey[ReadingTimeEntry.bookKey(name: mark.bookName ?? "", author: mark.bookAuthor ?? "")] else {
                contents.skippedBookmarks += 1
                continue
            }
            contents.bookmarks.append(mark.toBookmark(book: book))
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var reading: [ReadingTimeEntry] = []
        for record in decodeList(LegadoReadRecord.self, files["readRecord.json"]) {
            guard let name = record.bookName, !name.isEmpty, let readTime = record.readTime, readTime > 0 else { continue }
            let last = Date(timeIntervalSince1970: Double(record.lastRead ?? 0) / 1000)
            reading = ReadingTimeStats.adding(
                Double(readTime) / 1000, bookName: name, author: "", day: ReadingTimeStats.dayKey(last, calendar: calendar), to: reading
            )
        }
        contents.readingTime = reading
        return contents
    }

    private static func decodeList<T: Decodable>(_ type: T.Type, _ data: Data?) -> [T] {
        guard let data else { return [] }
        return (try? LegadoImportDecoding.decodeArrayOrSingle(type, from: data)) ?? []
    }
}

private func date(fromMillis millis: Int64?) -> Date? {
    guard let millis, millis > 0 else { return nil }
    return Date(timeIntervalSince1970: Double(millis) / 1000)
}

private func nonEmpty(_ text: String?) -> String? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return text
}

/// `Book.kt` (bookshelf.json).
private struct LegadoBook: Decodable {
    var bookUrl: String?
    var tocUrl: String?
    var origin: String?
    var name: String?
    var author: String?
    var coverUrl: String?
    var customCoverUrl: String?
    var intro: String?
    var customIntro: String?
    var type: Int?
    var group: Int64?
    var latestChapterTitle: String?
    var latestChapterTime: Int64?
    var totalChapterNum: Int?
    var durChapterTitle: String?
    var durChapterIndex: Int?
    var durChapterPos: Int?
    var durChapterTime: Int64?
    var canUpdate: Bool?
    var order: Int?

    /// nil for a local book (`origin == "loc_book"`, or no source): its file isn't in the backup.
    func toShelfBook(groups: [LegadoBookGroup]) -> ShelfBook? {
        guard let origin = nonEmpty(origin), origin != "loc_book", !origin.hasPrefix("webDav::"),
              let bookUrl = nonEmpty(bookUrl), let name = nonEmpty(name) else { return nil }
        let mask = group ?? 0
        let groupNames = groups.filter { mask & $0.groupId != 0 }.compactMap(\.groupName)
        let lastRead = date(fromMillis: durChapterTime)
        return ShelfBook(
            bookSourceUrl: origin, bookUrl: bookUrl, name: name, author: nonEmpty(author),
            coverUrl: nonEmpty(customCoverUrl) ?? nonEmpty(coverUrl), intro: nonEmpty(customIntro) ?? nonEmpty(intro),
            tocUrl: nonEmpty(tocUrl) ?? bookUrl, lastChapterTitle: nonEmpty(latestChapterTitle),
            addedAt: lastRead ?? Date(), groups: groupNames,
            lastReadChapterIndex: max(durChapterIndex ?? 0, 0), lastReadChapterTitle: nonEmpty(durChapterTitle),
            lastReadCharacterOffset: max(durChapterPos ?? 0, 0), lastReadAt: lastRead,
            totalChapterCount: (totalChapterNum ?? 0) > 0 ? totalChapterNum : nil, canUpdate: canUpdate,
            latestChapterAt: date(fromMillis: latestChapterTime), order: order
        )
    }
}

/// `BookGroup.kt`: `groupId` is one bit of a book's `group` mask; built-in groups are negative.
private struct LegadoBookGroup: Decodable {
    var groupId: Int64
    var groupName: String?
    var order: Int?
}

/// `Bookmark.kt`: keyed by book name / author only, so it's matched to an imported shelf book.
private struct LegadoBookmark: Decodable {
    var time: Int64?
    var bookName: String?
    var bookAuthor: String?
    var chapterIndex: Int?
    var chapterPos: Int?
    var chapterName: String?
    var bookText: String?
    var content: String?

    func toBookmark(book: ShelfBook) -> Bookmark {
        Bookmark(
            id: "legado-\(time ?? 0)-\(book.bookUrl)", isLocal: false, bookSourceUrl: book.bookSourceUrl,
            bookIdentifier: book.bookUrl, tocUrl: book.tocUrl, bookTitle: book.name,
            chapterIndex: max(chapterIndex ?? 0, 0), chapterTitle: chapterName ?? "",
            characterOffset: chapterPos, excerpt: nonEmpty(bookText), note: nonEmpty(content),
            createdAt: date(fromMillis: time) ?? Date()
        )
    }
}

/// `HttpTTS.kt`. Its URL is a Legado request template; the common `{{speakText}}` /
/// `{{java.encodeURI(speakText)}}` placeholders become this app's `{{text}}`. Templates that still
/// rely on other JS are left out -- this app can't run them.
private struct LegadoHttpTTS: Decodable {
    var id: Int64?
    var name: String?
    var url: String?
    var header: String?

    func toEngine() -> HttpTTSEngine? {
        guard let name = nonEmpty(name), var template = nonEmpty(url) else { return nil }
        for placeholder in ["{{java.encodeURI(speakText)}}", "{{encodeURI(speakText)}}", "{{speakText}}"] {
            template = template.replacingOccurrences(of: placeholder, with: "{{text}}")
        }
        guard template.contains("{{text}}"),
              template.replacingOccurrences(of: "{{text}}", with: "").range(of: "{{") == nil else { return nil }
        return HttpTTSEngine(id: "legado-tts-\(id ?? 0)", name: name, urlTemplate: template, header: nonEmpty(header))
    }
}

/// `ReadRecord.kt`: total milliseconds read per book (per device), and when it was last read.
private struct LegadoReadRecord: Decodable {
    var bookName: String?
    var readTime: Int64?
    var lastRead: Int64?
}
