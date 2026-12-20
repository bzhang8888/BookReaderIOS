import Foundation

/// What a file handed to the app from outside is -- 「用拾光打开」 from 文件 / 微信 / 邮件 / AirDrop.
/// Books (TXT / EPUB / PDF) go to local-book import; JSON is one of the Legado shareables (book
/// sources, 订阅源, 净化规则, ...) told apart by its fields, the way Legado's own
/// `FileAssociationActivity` sorts an opened JSON file.
public enum OpenedFileKind: Equatable, Sendable {
    /// `format` is "txt", "epub" or "pdf".
    case localBook(format: String)
    case bookSources
    case rssSources
    case replaceRules
    case dictRules
    case txtTocRules
    case httpTTS
    case bookList
    case unknown

    public var displayName: String {
        switch self {
        case .localBook(let format): return format == "txt" ? "TXT 小说" : format.uppercased() + " 电子书"
        case .bookSources: return "书源"
        case .rssSources: return "订阅源"
        case .replaceRules: return "替换净化规则"
        case .dictRules: return "词典规则"
        case .txtTocRules: return "TXT 分章规则"
        case .httpTTS: return "朗读引擎"
        case .bookList: return "书单"
        case .unknown: return "未知文件"
        }
    }
}

public enum OpenedFileClassifier {
    public static func classify(fileName: String, data: Data) -> OpenedFileKind {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "epub":
            return .localBook(format: "epub")
        case "pdf":
            return .localBook(format: "pdf")
        case "json":
            return jsonKind(data) ?? .unknown
        case "txt", "text":
            // Sources and rules are often shared as .txt; only a file that really is one of
            // those JSON shapes counts as such, everything else is a novel.
            if looksLikeJSON(data), let kind = jsonKind(data) { return kind }
            return .localBook(format: "txt")
        default:
            // No (or an odd) extension -- common for files saved out of chat apps. Go by content.
            if data.starts(with: [0x25, 0x50, 0x44, 0x46]) { return .localBook(format: "pdf") }  // %PDF
            if isEpub(data) { return .localBook(format: "epub") }
            if looksLikeJSON(data), let kind = jsonKind(data) { return kind }
            if isMostlyText(data) { return .localBook(format: "txt") }
            return .unknown
        }
    }

    /// The kind of a Legado JSON export, judged by the first object's fields; `nil` when the data
    /// isn't JSON or matches none of them.
    public static func jsonKind(_ data: Data) -> OpenedFileKind? {
        guard let root = try? JSONSerialization.jsonObject(with: stripBOM(data), options: [.fragmentsAllowed]) else { return nil }
        let objects: [[String: Any]]
        if let array = root as? [Any] {
            objects = array.compactMap { $0 as? [String: Any] }
        } else if let object = root as? [String: Any] {
            objects = [object]
        } else {
            return nil
        }
        guard let first = objects.first else { return nil }
        let keys = Set(first.keys)
        if keys.contains("bookSourceUrl") { return .bookSources }
        if keys.contains("sourceUrl"), keys.contains("sourceName") || keys.contains("ruleArticles") { return .rssSources }
        if keys.contains("pattern"), keys.contains("replacement") || keys.contains("isRegex") || keys.contains("scope") {
            return .replaceRules
        }
        if keys.contains("urlRule"), keys.contains("showRule") { return .dictRules }
        if keys.contains("rule"), keys.contains("name"),
           keys.contains("example") || keys.contains("serialNumber") || keys.contains("enable") {
            return .txtTocRules
        }
        if keys.contains("url"), keys.contains("name"), keys.contains("contentType") || keys.contains("concurrentRate") {
            return .httpTTS
        }
        if keys.contains("name"), keys.isSubset(of: ["name", "author", "intro"]) { return .bookList }
        return nil
    }

    private static func looksLikeJSON(_ data: Data) -> Bool {
        let first = stripBOM(data).prefix(512).first { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09) }
        return first == UInt8(ascii: "[") || first == UInt8(ascii: "{")
    }

    private static func stripBOM(_ data: Data) -> Data {
        data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
    }

    /// A ZIP whose first entry is the EPUB `mimetype` file.
    private static func isEpub(_ data: Data) -> Bool {
        guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]) else { return false }
        let head = data.prefix(120)
        return String(decoding: head, as: UTF8.self).contains("application/epub+zip")
    }

    /// Text-ish: no NUL bytes in the first chunk (UTF-8/GBK text never has them; binaries do).
    private static func isMostlyText(_ data: Data) -> Bool {
        let head = data.prefix(4096)
        return !head.isEmpty && !head.contains(0)
    }
}
