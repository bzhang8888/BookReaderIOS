import Foundation
import BookSourceModel

/// Legado's request-URL format (`AnalyzeUrl`): a URL optionally followed by `,{...}` JSON options
/// -- `method`, `body`, `headers`, `charset`, `webView`, ... -- used by search URLs, by any rule
/// that produces a detail/toc/content URL, and by `java.ajax`.
public struct RuleURLOptions: Equatable {
    public var url: String
    public var method: String
    public var headers: [String: String]
    public var body: String?
    public var charset: String?
    /// `"webView": true` asks for a browser-rendered page (the app loads it in a WKWebView).
    public var webView: Bool
    /// `"webJs"`: JS run in that browser after loading; its result is the page body.
    public var webJs: String? = nil

    public static func parse(_ raw: String) -> RuleURLOptions {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = RuleURLOptions(url: trimmed, method: "GET", headers: [:], body: nil, charset: nil, webView: false)
        guard let range = optionsStart(in: trimmed) else { return result }
        let optionsText = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let object = LenientJSON.object(optionsText) else { return result }

        result.url = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if let method = object["method"] as? String, !method.isEmpty { result.method = method.uppercased() }
        if let body = object["body"] {
            result.body = body as? String ?? (try? JSONSerialization.data(withJSONObject: body)).flatMap { String(data: $0, encoding: .utf8) }
        }
        if let headers = object["headers"] as? [String: Any] {
            result.headers = headers.mapValues { "\($0)" }
        } else if let headerText = object["headers"] as? String, let headerData = headerText.data(using: .utf8),
                  let headers = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any] {
            result.headers = headers.mapValues { "\($0)" }
        }
        result.charset = object["charset"] as? String
        if let webJs = object["webJs"] as? String, !webJs.isEmpty { result.webJs = webJs }
        if let webView = object["webView"] {
            result.webView = (webView as? Bool) ?? ((webView as? String).map { !$0.isEmpty && $0 != "false" } ?? false)
        }
        return result
    }

    /// The `,` before the options object: the first `,{` whose remainder parses as a JSON object
    /// (a `,{` can also appear inside the URL's own query string), read as leniently as GSON.
    private static func optionsStart(in text: String) -> Range<String.Index>? {
        var searchStart = text.startIndex
        while let comma = text.range(of: ",", range: searchStart..<text.endIndex) {
            let rest = text[comma.upperBound...].drop { $0 == " " || $0 == "\n" || $0 == "\t" }
            if rest.first == "{", LenientJSON.object(String(rest)) != nil {
                return comma
            }
            searchStart = comma.upperBound
        }
        return nil
    }
}

/// Chinese numerals in chapter titles -> digits (`java.toNumChapter`: 第一百二十三章 -> 第123章).
public enum ChineseNumber {
    private static let digits: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "壹": 1, "二": 2, "贰": 2, "两": 2, "三": 3, "叁": 3, "四": 4, "肆": 4,
        "五": 5, "伍": 5, "六": 6, "陆": 6, "七": 7, "柒": 7, "八": 8, "捌": 8, "九": 9, "玖": 9,
    ]
    private static let units: [Character: Int] = ["十": 10, "拾": 10, "百": 100, "佰": 100, "千": 1000, "仟": 1000]
    private static let bigUnits: [Character: Int] = ["万": 10_000, "萬": 10_000, "亿": 100_000_000]

    public static func toInt(_ text: String) -> Int? {
        if let plain = Int(text) { return plain }
        guard !text.isEmpty, text.allSatisfy({ digits[$0] != nil || units[$0] != nil || bigUnits[$0] != nil }) else { return nil }
        // Digit-by-digit form (一二三 -> 123).
        if text.allSatisfy({ digits[$0] != nil }) {
            return text.reduce(0) { $0 * 10 + digits[$1]! }
        }
        var total = 0
        var section = 0
        var number = 0
        for char in text {
            if let digit = digits[char] {
                number = digit
            } else if let unit = units[char] {
                section += (number == 0 ? 1 : number) * unit
                number = 0
            } else if let big = bigUnits[char] {
                total += (section + number) * big
                section = 0
                number = 0
            }
        }
        return total + section + number
    }

    private static let chapterPattern = try! NSRegularExpression(pattern: "(第)([零〇一二两三四五六七八九十百千万萬亿壹贰叁肆伍陆柒捌玖拾佰仟]+)([章节回卷集部篇])")

    public static func numberingChapter(_ title: String) -> String {
        let ns = title as NSString
        var output = title
        for match in chapterPattern.matches(in: title, range: NSRange(location: 0, length: ns.length)).reversed() {
            let numeral = ns.substring(with: match.range(at: 2))
            guard let value = toInt(numeral) else { continue }
            let replacement = ns.substring(with: match.range(at: 1)) + String(value) + ns.substring(with: match.range(at: 3))
            output = (output as NSString).replacingCharacters(in: match.range, with: replacement)
        }
        return output
    }
}

