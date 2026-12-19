import Foundation

/// The JSONPath subset book sources use: `$`-rooted (or bare) dot/bracket navigation, `[n]` array
/// indexing (negative-from-end supported), `[*]` wildcard expansion, `..name` recursive descent,
/// unions (`[0,2]`, `['a','b']`), slices (`[1:]`, `[:-1]`, `[0:10:2]`) and filters
/// (`[?(@.volume == false)]`, `[?(@.id > 3 && @.name)]`, `[?(@.title =~ /第.+章/)]`). No functions.
public enum JSONPathEvaluator {
    enum Segment: Equatable {
        case key(String)
        case index(Int)
        case wildcard
        case recursiveKey(String)
        case union([Segment])
        case slice(start: Int?, end: Int?, step: Int)
        case filter(String)
    }

    public static func extractValues(_ path: String, from root: JSONValue) -> [JSONValue] {
        let segments = parseSegments(path.trimmingCharacters(in: .whitespaces))
        guard !segments.isEmpty else { return [root] }
        return apply(segments, to: root)
    }

    /// Scalars as text; an array of scalars contributes each of its elements (Legado's
    /// getStringList of `$.tags` lists the tags).
    public static func extractStrings(_ path: String, from root: JSONValue) -> [String] {
        extractValues(path, from: root).flatMap { value -> [String] in
            if case .array(let elements) = value { return elements.compactMap { $0.stringValue } }
            return value.stringValue.map { [$0] } ?? []
        }
    }

    // MARK: - Parsing

    static func parseSegments(_ path: String) -> [Segment] {
        let chars = Array(path)
        var i = 0
        if i < chars.count, chars[i] == "$" { i += 1 }

        var segments: [Segment] = []
        while i < chars.count {
            if chars[i] == "." {
                i += 1
                if i < chars.count, chars[i] == "." {
                    i += 1
                    let name = scanName(chars, &i)
                    if !name.isEmpty { segments.append(.recursiveKey(name)) }
                } else {
                    let name = scanName(chars, &i)
                    if !name.isEmpty { segments.append(.key(name)) }
                }
            } else if chars[i] == "[" {
                i += 1
                var inner = ""
                var depth = 0
                var quote: Character?
                while i < chars.count {
                    let c = chars[i]
                    if let q = quote {
                        if c == q { quote = nil }
                    } else if c == "'" || c == "\"" {
                        quote = c
                    } else if c == "[" || c == "(" {
                        depth += 1
                    } else if c == ")" {
                        depth -= 1
                    } else if c == "]" {
                        if depth == 0 { break }
                        depth -= 1
                    }
                    inner.append(c)
                    i += 1
                }
                if i < chars.count { i += 1 } // consume ']'
                segments.append(contentsOf: parseBracketContent(inner))
            } else {
                let name = scanName(chars, &i)
                if !name.isEmpty { segments.append(.key(name)) }
            }
        }
        return segments
    }

    private static func scanName(_ chars: [Character], _ i: inout Int) -> String {
        var name = ""
        while i < chars.count, chars[i] != ".", chars[i] != "[" {
            name.append(chars[i])
            i += 1
        }
        return name
    }

    private static func parseBracketContent(_ raw: String) -> [Segment] {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed == "*" { return [.wildcard] }
        if let idx = Int(trimmed) { return [.index(idx)] }
        if trimmed.hasPrefix("?") {
            var expression = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            if expression.hasPrefix("("), expression.hasSuffix(")") { expression = String(expression.dropFirst().dropLast()) }
            return [.filter(expression)]
        }
        let parts = splitTopLevel(trimmed, by: ",")
        if parts.count > 1 {
            return [.union(parts.flatMap { parseBracketContent($0) })]
        }
        if trimmed.contains(":"), !trimmed.hasPrefix("'"), !trimmed.hasPrefix("\"") {
            let bounds = trimmed.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if bounds.count <= 3, bounds.allSatisfy({ $0.isEmpty || Int($0) != nil }) {
                let step = bounds.count == 3 ? (Int(bounds[2]) ?? 1) : 1
                return [.slice(start: Int(bounds[0]), end: Int(bounds[1]), step: step == 0 ? 1 : step)]
            }
        }

        var key = trimmed
        if key.count >= 2,
           (key.hasPrefix("'") && key.hasSuffix("'")) || (key.hasPrefix("\"") && key.hasSuffix("\"")) {
            key = String(key.dropFirst().dropLast())
        }
        return key.isEmpty ? [] : [.key(key)]
    }

    // MARK: - Evaluation

    private static func apply(_ segments: [Segment], to root: JSONValue) -> [JSONValue] {
        var current: [JSONValue] = [root]
        for segment in segments {
            var next: [JSONValue] = []
            for value in current {
                switch segment {
                case .key(let name):
                    if let v = value[name] { next.append(v) }
                case .index(let idx):
                    if let v = value[idx] { next.append(v) }
                case .wildcard:
                    switch value {
                    case .array(let arr): next.append(contentsOf: arr)
                    case .object(let dict): next.append(contentsOf: dict.values)
                    default: break
                    }
                case .recursiveKey(let name):
                    next.append(contentsOf: recursiveSearch(value, key: name))
                case .union(let members):
                    for member in members { next.append(contentsOf: apply([member], to: value)) }
                case .slice(let start, let end, let step):
                    guard case .array(let arr) = value else { break }
                    next.append(contentsOf: slice(arr, start: start, end: end, step: step))
                case .filter(let expression):
                    let candidates: [JSONValue]
                    switch value {
                    case .array(let arr): candidates = arr
                    case .object(let dict): candidates = dict.keys.sorted().compactMap { dict[$0] }
                    default: candidates = []
                    }
                    next.append(contentsOf: candidates.filter { FilterExpression.matches(expression, item: $0) })
                }
            }
            current = next
        }
        return current
    }

    private static func slice(_ arr: [JSONValue], start: Int?, end: Int?, step: Int) -> [JSONValue] {
        let count = arr.count
        func clamp(_ i: Int) -> Int { min(max(i < 0 ? i + count : i, 0), count) }
        if step > 0 {
            let s = clamp(start ?? 0), e = clamp(end ?? count)
            return s < e ? stride(from: s, to: e, by: step).map { arr[$0] } : []
        }
        let s = start.map { min(max($0 < 0 ? $0 + count : $0, -1), count - 1) } ?? count - 1
        let e = end.map { min(max($0 < 0 ? $0 + count : $0, -1), count - 1) } ?? -1
        return s > e ? stride(from: s, to: e, by: step).map { arr[$0] } : []
    }

    /// Splits on `separator` outside quotes, brackets and parentheses.
    static func splitTopLevel(_ text: String, by separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        for c in text {
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
            } else if c == "(" || c == "[" {
                depth += 1
            } else if c == ")" || c == "]" {
                depth -= 1
            } else if c == separator, depth == 0 {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            }
            current.append(c)
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts
    }

    private static func recursiveSearch(_ value: JSONValue, key: String) -> [JSONValue] {
        var results: [JSONValue] = []
        switch value {
        case .object(let dict):
            if let match = dict[key] { results.append(match) }
            for child in dict.values { results.append(contentsOf: recursiveSearch(child, key: key)) }
        case .array(let arr):
            for child in arr { results.append(contentsOf: recursiveSearch(child, key: key)) }
        default:
            break
        }
        return results
    }
}

/// The `[?(...)]` filter language: `@.path` operands, literals (numbers, quoted strings, true,
/// false, null), `== != < <= > >=`, `=~ /regex/flags`, `!`, `&&`, `||` and parentheses. A bare
/// `@.path` tests that the value exists and isn't false/null/empty.
enum FilterExpression {
    static func matches(_ expression: String, item: JSONValue) -> Bool {
        let expr = expression.trimmingCharacters(in: .whitespaces)
        let orParts = split(expr, by: "||")
        if orParts.count > 1 { return orParts.contains { matches($0, item: item) } }
        let andParts = split(expr, by: "&&")
        if andParts.count > 1 { return andParts.allSatisfy { matches($0, item: item) } }
        if expr.hasPrefix("("), expr.hasSuffix(")"), balanced(String(expr.dropFirst().dropLast())) {
            return matches(String(expr.dropFirst().dropLast()), item: item)
        }
        if expr.hasPrefix("!"), !expr.hasPrefix("!=") {
            return !matches(String(expr.dropFirst()), item: item)
        }
        for op in ["=~", "==", "!=", "<=", ">=", "<", ">"] {
            if let range = rangeOutsideQuotes(of: op, in: expr) {
                let lhs = String(expr[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let rhs = String(expr[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                return compare(operand(lhs, item: item), op, rhs: rhs, item: item)
            }
        }
        guard let value = operand(expr, item: item) else { return false }
        return truthy(value)
    }

    private static func operand(_ text: String, item: JSONValue) -> JSONValue? {
        if text.hasPrefix("@") {
            let values = JSONPathEvaluator.extractValues("$" + text.dropFirst(), from: item)
            return values.first
        }
        if text == "true" { return .bool(true) }
        if text == "false" { return .bool(false) }
        if text == "null" { return .null }
        if let n = Double(text) { return .number(n) }
        if text.count >= 2, let first = text.first, first == "'" || first == "\"", text.last == first {
            return .string(String(text.dropFirst().dropLast()))
        }
        return nil
    }

    private static func compare(_ lhs: JSONValue?, _ op: String, rhs rhsText: String, item: JSONValue) -> Bool {
        if op == "=~" {
            guard let text = lhs?.stringValue else { return false }
            var pattern = rhsText
            var options: NSRegularExpression.Options = []
            if pattern.hasPrefix("/"), let close = pattern.lastIndex(of: "/"), close > pattern.startIndex {
                let flags = pattern[pattern.index(after: close)...]
                if flags.contains("i") { options.insert(.caseInsensitive) }
                pattern = String(pattern[pattern.index(after: pattern.startIndex)..<close])
            }
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return false }
            return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        let rhs = operand(rhsText, item: item)
        guard let lhs else { return op == "!=" ? rhs != nil && rhs != .null : (op == "==" && rhs == .null) }
        guard let rhs else { return op == "!=" }
        if case .number(let a) = lhs, let b = number(rhs) { return order(a, b, op) }
        if case .number(let b) = rhs, let a = number(lhs) { return order(a, b, op) }
        if case .string(let a) = lhs, case .string(let b) = rhs { return order(a, b, op) }
        switch op {
        case "==": return lhs == rhs || lhs.stringValue == rhs.stringValue
        case "!=": return !(lhs == rhs || lhs.stringValue == rhs.stringValue)
        default: return false
        }
    }

    private static func number(_ value: JSONValue) -> Double? {
        switch value {
        case .number(let n): return n
        case .string(let s): return Double(s)
        default: return nil
        }
    }

    private static func order<T: Comparable>(_ a: T, _ b: T, _ op: String) -> Bool {
        switch op {
        case "==": return a == b
        case "!=": return a != b
        case "<": return a < b
        case "<=": return a <= b
        case ">": return a > b
        case ">=": return a >= b
        default: return false
        }
    }

    private static func truthy(_ value: JSONValue) -> Bool {
        switch value {
        case .null: return false
        case .bool(let b): return b
        case .string(let s): return !s.isEmpty
        case .array(let a): return !a.isEmpty
        default: return true
        }
    }

    private static func balanced(_ text: String) -> Bool {
        var depth = 0
        for c in text {
            if c == "(" { depth += 1 }
            if c == ")" { depth -= 1; if depth < 0 { return false } }
        }
        return depth == 0
    }

    /// Splits on a two-character operator outside quotes and parentheses.
    private static func split(_ text: String, by op: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
            } else if c == "(" {
                depth += 1
            } else if c == ")" {
                depth -= 1
            } else if depth == 0, text[i...].hasPrefix(op) {
                parts.append(current)
                current = ""
                i = text.index(i, offsetBy: op.count)
                continue
            }
            current.append(c)
            i = text.index(after: i)
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func rangeOutsideQuotes(of op: String, in text: String) -> Range<String.Index>? {
        var quote: Character?
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
            } else if text[i...].hasPrefix(op) {
                return i..<text.index(i, offsetBy: op.count)
            }
            i = text.index(after: i)
        }
        return nil
    }
}
