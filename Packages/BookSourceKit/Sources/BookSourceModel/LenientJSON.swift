import Foundation

/// GSON-lenient JSON objects, the way Legado reads URL options and header maps: single-quoted
/// strings, unquoted keys and curly quotes (`{webView:“true”}`) are normalised to strict JSON
/// first.
public enum LenientJSON {
    public static func object(_ text: String) -> [String: Any]? {
        if let data = text.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object
        }
        let normalised = normalise(text)
        guard let data = normalised.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Strict JSON text for `text` when it reads as a lenient JSON object, else `text` unchanged.
    public static func strictText(_ text: String) -> String {
        guard object(text) != nil else { return text }
        if let data = text.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil { return text }
        return normalise(text)
    }

    static func normalise(_ text: String) -> String {
        var out = ""
        let chars = Array(text)
        var i = 0
        var expectKey = false
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "\"", "'", "\u{201C}", "\u{2018}":
                // A string: emit it double-quoted, escaping inner double quotes.
                let closers: Set<Character> = c == "\"" ? ["\""] : c == "'" ? ["'"] : c == "\u{201C}" ? ["\u{201D}", "\u{201C}"] : ["\u{2019}", "\u{2018}"]
                out.append("\"")
                i += 1
                while i < chars.count, !closers.contains(chars[i]) {
                    if chars[i] == "\\", i + 1 < chars.count {
                        // `\'` is only an escape inside single quotes; JSON spells it `'`.
                        if chars[i + 1] == "'" { out.append("'") } else { out.append(chars[i]); out.append(chars[i + 1]) }
                        i += 2
                        continue
                    }
                    if chars[i] == "\"" { out.append("\\") }
                    out.append(chars[i])
                    i += 1
                }
                out.append("\"")
                i += 1
                expectKey = false
                continue
            case "{", ",":
                out.append(c)
                expectKey = true
            case _ where expectKey && (c.isLetter || c == "_" || c == "$"):
                // An unquoted key.
                var key = ""
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" || chars[i] == "$" {
                    key.append(chars[i]); i += 1
                }
                var j = i
                while j < chars.count, chars[j] == " " || chars[j] == "\t" || chars[j] == "\n" { j += 1 }
                if j < chars.count, chars[j] == ":" { out += "\"\(key)\"" } else { out += key }
                expectKey = false
                continue
            case " ", "\t", "\n", "\r":
                out.append(c)
            default:
                out.append(c)
                expectKey = false
            }
            i += 1
        }
        return out
    }
}
