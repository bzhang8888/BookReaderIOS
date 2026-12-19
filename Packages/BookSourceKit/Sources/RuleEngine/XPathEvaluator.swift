import Foundation
import SwiftSoup

/// An XPath subset evaluator against a SwiftSoup DOM: `/`/`//` steps, the `following-sibling::`,
/// `preceding-sibling::`, `parent::`, `ancestor::`, `self::` and `descendant::` axes (and `..`/
/// `.`), tag/`*`/`node()`/`text()`/`@attr` node tests, and predicates -- the fast forms (`[N]`,
/// `[last()]`, `[position()>N]`, `[@attr="v"]`, ...) plus general expressions with `and`/`or`,
/// `not()`, comparisons, `contains`/`starts-with`/`ends-with`/`normalize-space`/
/// `string-length`/`count`, child paths (`[span]`) and `text()`. Not full XPath 1.0; anything
/// else still throws `.notYetImplemented` rather than silently mis-selecting.
public enum XPathEvaluator {
    enum Axis {
        case child
        case descendantOrSelf
        case followingSibling
        case precedingSibling
        case parent
        case ancestor
        case selfAxis
        case descendant
    }

    enum NodeTest: Equatable {
        case tag(String)
        case wildcard
        case text
        case attribute(String)
    }

    enum PredicateKind {
        case index(Int)
        case last
        case positionGreaterThan(Int)
        case positionLessThan(Int)
        case attributeEquals(name: String, value: String)
        case attributeExists(String)
        case textEquals(String)
        case expression(XPathExpression)
    }

    struct Step {
        var axis: Axis
        var nodeTest: NodeTest
        var predicates: [PredicateKind]
    }

    public static func extractElements(_ path: String, root: Elements) throws -> Elements {
        let steps = try parse(path)
        var current = root.array()
        for step in steps {
            switch step.nodeTest {
            case .attribute, .text:
                throw RuleEngineError.notYetImplemented("XPath: @attr/text() must be the final step")
            case .tag, .wildcard:
                current = try selectElements(step, from: current)
            }
        }
        let result = Elements()
        for el in current { result.add(el) }
        return result
    }

    public static func extractStrings(_ path: String, root: Elements) throws -> [String] {
        let steps = try parse(path)
        guard !steps.isEmpty else { return [] }

        var current = root.array()
        for (index, step) in steps.enumerated() {
            let isLast = index == steps.count - 1
            switch step.nodeTest {
            case .attribute(let name):
                guard isLast else { throw RuleEngineError.notYetImplemented("XPath: @attr must be the final step") }
                return try current.compactMap { el -> String? in
                    let value = try el.attr(name)
                    return value.isEmpty ? nil : value
                }
            case .text:
                guard isLast else { throw RuleEngineError.notYetImplemented("XPath: text() must be the final step") }
                return try current.map { try $0.text() }
            case .tag, .wildcard:
                current = try selectElements(step, from: current)
            }
        }
        // Chain ended on a tag/wildcard step with no explicit extraction -- default to text(),
        // mirroring how the Default/CSS chain evaluator treats a bare trailing selector.
        return try current.map { try $0.text() }
    }

    // MARK: - Element selection

    private static func selectElements(_ step: Step, from elements: [Element]) throws -> [Element] {
        var candidates: [Element] = []
        for el in elements {
            switch step.axis {
            case .child:
                candidates.append(contentsOf: matchingChildren(step.nodeTest, of: el))
            case .descendantOrSelf:
                candidates.append(contentsOf: try matchingDescendants(step.nodeTest, of: el))
            case .followingSibling:
                candidates.append(contentsOf: matchingFollowingSiblings(step.nodeTest, of: el))
            case .precedingSibling:
                guard let parent = el.parent() else { continue }
                let siblings = parent.children().array()
                guard let selfIndex = siblings.firstIndex(where: { $0 === el }) else { continue }
                // Reverse axis: nearest first, so [1] is the immediately preceding sibling.
                candidates.append(contentsOf: siblings[..<selfIndex].reversed().filter { matches(step.nodeTest, $0) })
            case .parent:
                if let parent = el.parent(), !(parent is Document), matches(step.nodeTest, parent) { candidates.append(parent) }
            case .ancestor:
                var node = el.parent()
                while let current = node, !(current is Document) {
                    if matches(step.nodeTest, current) { candidates.append(current) }
                    node = current.parent()
                }
            case .selfAxis:
                if matches(step.nodeTest, el) { candidates.append(el) }
            case .descendant:
                let all = try matchingDescendants(step.nodeTest, of: el)
                candidates.append(contentsOf: all.filter { $0 !== el })
            }
        }
        // A node reached from several context nodes counts once, in document order of arrival.
        var seen = Set<ObjectIdentifier>()
        candidates = candidates.filter { seen.insert(ObjectIdentifier($0)).inserted }
        return try applyPredicates(step.predicates, to: candidates)
    }

    static func matches(_ nodeTest: NodeTest, _ element: Element) -> Bool {
        switch nodeTest {
        case .tag(let name): return element.tagName().lowercased() == name.lowercased()
        case .wildcard: return true
        case .text, .attribute: return false
        }
    }

    private static func matchingChildren(_ nodeTest: NodeTest, of element: Element) -> [Element] {
        switch nodeTest {
        case .tag(let name):
            return element.children().array().filter { $0.tagName().lowercased() == name.lowercased() }
        case .wildcard:
            return element.children().array()
        case .text, .attribute:
            return []
        }
    }

    private static func matchingDescendants(_ nodeTest: NodeTest, of element: Element) throws -> [Element] {
        switch nodeTest {
        case .tag(let name):
            return try element.getElementsByTag(name).array()
        case .wildcard:
            return try element.select("*").array()
        case .text, .attribute:
            return []
        }
    }

    /// XPath's `following-sibling::` axis: all siblings (same parent) that appear *after* the
    /// current element in document order — not just the immediate next one.
    private static func matchingFollowingSiblings(_ nodeTest: NodeTest, of element: Element) -> [Element] {
        guard let parent = element.parent() else { return [] }
        let siblings = parent.children().array()
        guard let selfIndex = siblings.firstIndex(where: { $0 === element }) else { return [] }
        let following = siblings[(selfIndex + 1)...]
        switch nodeTest {
        case .tag(let name):
            return following.filter { $0.tagName().lowercased() == name.lowercased() }
        case .wildcard:
            return Array(following)
        case .text, .attribute:
            return []
        }
    }

    private static func applyPredicates(_ predicates: [PredicateKind], to elements: [Element]) throws -> [Element] {
        var current = elements
        for predicate in predicates {
            switch predicate {
            case .index(let n):
                // XPath predicate indices are 1-based.
                let i = n - 1
                current = (i >= 0 && i < current.count) ? [current[i]] : []
            case .last:
                current = current.isEmpty ? [] : [current[current.count - 1]]
            case .positionGreaterThan(let n):
                current = current.enumerated().filter { $0.offset + 1 > n }.map(\.element)
            case .positionLessThan(let n):
                current = current.enumerated().filter { $0.offset + 1 < n }.map(\.element)
            case .attributeEquals(let name, let value):
                current = try current.filter { try $0.attr(name) == value }
            case .attributeExists(let name):
                current = current.filter { $0.hasAttr(name) }
            case .textEquals(let value):
                current = try current.filter { try $0.text() == value }
            case .expression(let expression):
                let size = current.count
                current = current.enumerated().filter { offset, element in
                    let value = expression.evaluate(element, position: offset + 1, size: size)
                    // A bare number is a position test, as in XPath.
                    if case .number(let n) = value { return Double(offset + 1) == n }
                    return value.boolean
                }.map(\.element)
            }
        }
        return current
    }

    // MARK: - Parsing

    static func parse(_ path: String) throws -> [Step] {
        try splitSteps(path.trimmingCharacters(in: .whitespacesAndNewlines)).map { axis, text in
            // An explicit axis like "following-sibling::" appears *within* a step's text (after
            // the "/"-based split above), not as a step separator -- it overrides whatever axis
            // the leading "/"/"//" implied.
            var effectiveAxis = axis
            var stepText = text
            let axes: [(String, Axis)] = [
                ("following-sibling::", .followingSibling), ("preceding-sibling::", .precedingSibling),
                ("parent::", .parent), ("ancestor-or-self::", .ancestor), ("ancestor::", .ancestor),
                ("self::", .selfAxis), ("descendant-or-self::", .descendantOrSelf), ("descendant::", .descendant),
                ("child::", .child),
            ]
            for (prefix, explicitAxis) in axes where stepText.hasPrefix(prefix) {
                effectiveAxis = explicitAxis
                stepText = String(stepText.dropFirst(prefix.count))
                break
            }
            if stepText == ".." { effectiveAxis = .parent; stepText = "*" }
            if stepText == "." { effectiveAxis = .selfAxis; stepText = "*" }

            let (base, predicateTexts) = extractBracketGroups(stepText)
            let nodeTest = try parseNodeTest(base)
            let predicates = try predicateTexts.map(parsePredicate)
            return Step(axis: effectiveAxis, nodeTest: nodeTest, predicates: predicates)
        }
    }

    /// Splits a path into `(axis, stepText)` pairs. `//` marks the *following* step as
    /// descendant-or-self; a lone `/` marks it as child. Bracket/quote depth is tracked so a
    /// `/` inside a predicate (e.g. `[@href="a/b"]`) isn't mistaken for a step separator.
    private static func splitSteps(_ path: String) -> [(axis: Axis, text: String)] {
        var result: [(Axis, String)] = []
        let chars = Array(path)
        var i = 0

        while i < chars.count {
            var axis: Axis = .child
            if chars[i] == "/" {
                i += 1
                if i < chars.count, chars[i] == "/" {
                    axis = .descendantOrSelf
                    i += 1
                }
            }

            var text = ""
            var depth = 0
            var quote: Character?
            while i < chars.count {
                let c = chars[i]
                if let q = quote {
                    text.append(c)
                    if c == q { quote = nil }
                    i += 1
                    continue
                }
                if c == "'" || c == "\"" { quote = c; text.append(c); i += 1; continue }
                if c == "[" { depth += 1; text.append(c); i += 1; continue }
                if c == "]" { depth -= 1; text.append(c); i += 1; continue }
                if c == "/" && depth == 0 { break }
                text.append(c)
                i += 1
            }

            if !text.isEmpty {
                result.append((axis, text))
            }
        }
        return result
    }

    /// Splits `stepText` into its bare node-test text and an ordered list of `[...]` predicate
    /// group contents (brackets stripped, quotes preserved for later unquoting).
    private static func extractBracketGroups(_ stepText: String) -> (base: String, groups: [String]) {
        var base = ""
        var groups: [String] = []
        let chars = Array(stepText)
        var i = 0
        while i < chars.count {
            if chars[i] == "[" {
                var depth = 1
                var group = ""
                i += 1
                var quote: Character?
                while i < chars.count && depth > 0 {
                    let c = chars[i]
                    if let q = quote {
                        if c == q { quote = nil }
                        group.append(c)
                        i += 1
                        continue
                    }
                    if c == "'" || c == "\"" { quote = c; group.append(c); i += 1; continue }
                    if c == "[" { depth += 1; group.append(c); i += 1; continue }
                    if c == "]" {
                        depth -= 1
                        if depth == 0 { i += 1; break }
                        group.append(c); i += 1; continue
                    }
                    group.append(c)
                    i += 1
                }
                groups.append(group)
            } else {
                base.append(chars[i])
                i += 1
            }
        }
        return (base, groups)
    }

    private static func parseNodeTest(_ base: String) throws -> NodeTest {
        let trimmed = base.trimmingCharacters(in: .whitespaces)
        if trimmed == "*" || trimmed == "node()" { return .wildcard }
        if trimmed == "text()" { return .text }
        if trimmed.hasPrefix("@") { return .attribute(String(trimmed.dropFirst())) }
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw RuleEngineError.notYetImplemented(
                "XPath node test '\(trimmed)' (supported: tag names, *, text(), @attr)"
            )
        }
        return .tag(trimmed)
    }

    /// `position() > 5` / `@class = "a"` -> `position()>5` / `@class="a"`; quoted text kept as is.
    private static func removingSpacesOutsideQuotes(_ text: String) -> String {
        var result = ""
        var quote: Character?
        for char in text {
            if let open = quote {
                if char == open { quote = nil }
                result.append(char)
            } else if char == "\"" || char == "'" {
                quote = char
                result.append(char)
            } else if !char.isWhitespace {
                result.append(char)
            }
        }
        return result
    }

    private static func parsePredicate(_ group: String) throws -> PredicateKind {
        let trimmed = removingSpacesOutsideQuotes(group)

        if let n = Int(trimmed) { return .index(n) }
        if trimmed == "last()" { return .last }
        if trimmed.hasPrefix("position()>"), let n = Int(trimmed.dropFirst("position()>".count)) {
            return .positionGreaterThan(n)
        }
        if trimmed.hasPrefix("position()<"), let n = Int(trimmed.dropFirst("position()<".count)) {
            return .positionLessThan(n)
        }
        if trimmed.hasPrefix("text()="), !group.contains(" and "), !group.contains(" or ") {
            return .textEquals(unquote(String(trimmed.dropFirst("text()=".count))))
        }
        if trimmed.hasPrefix("@"), !group.contains(" and "), !group.contains(" or "),
           !trimmed.contains("!="), !trimmed.contains("<"), !trimmed.contains(">"), !trimmed.contains("(") {
            if let eqIndex = trimmed.firstIndex(of: "=") {
                let name = String(trimmed[trimmed.index(after: trimmed.startIndex)..<eqIndex])
                    .trimmingCharacters(in: .whitespaces)
                let value = unquote(String(trimmed[trimmed.index(after: eqIndex)...]))
                return .attributeEquals(name: name, value: value)
            }
            return .attributeExists(String(trimmed.dropFirst()))
        }

        if let expression = XPathExpression.parse(group) {
            return .expression(expression)
        }
        throw RuleEngineError.notYetImplemented(
            "XPath predicate '[\(trimmed)]' (supported: positions, @attr tests, text(), and/or/not, " +
            "comparisons, contains/starts-with/ends-with/normalize-space/string-length/count)"
        )
    }

    private static func unquote(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else { return trimmed }
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }
}

/// A parsed XPath predicate expression, evaluated per candidate element.
indirect enum XPathExpression {
    case or(XPathExpression, XPathExpression)
    case and(XPathExpression, XPathExpression)
    case compare(XPathExpression, String, XPathExpression)
    case function(String, [XPathExpression])
    case string(String)
    case number(Double)
    case attribute(String)
    case text
    case path([String])  // child path, e.g. `span` or `div/a`; last may be `@attr` or `text()`

    enum Value {
        case nodes([Element])
        case strings([String])
        case string(String)
        case number(Double)
        case bool(Bool)

        var boolean: Bool {
            switch self {
            case .nodes(let n): return !n.isEmpty
            case .strings(let s): return !s.isEmpty
            case .string(let s): return !s.isEmpty
            case .number(let n): return n != 0 && !n.isNaN
            case .bool(let b): return b
            }
        }

        var string: String {
            switch self {
            case .nodes(let n): return n.first.map { (try? $0.text()) ?? "" } ?? ""
            case .strings(let s): return s.first ?? ""
            case .string(let s): return s
            case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
            case .bool(let b): return b ? "true" : "false"
            }
        }

        var number: Double {
            switch self {
            case .number(let n): return n
            case .bool(let b): return b ? 1 : 0
            default: return Double(string.trimmingCharacters(in: .whitespaces)) ?? .nan
            }
        }
    }

    func evaluate(_ element: Element, position: Int, size: Int) -> Value {
        switch self {
        case .or(let a, let b):
            return .bool(a.evaluate(element, position: position, size: size).boolean || b.evaluate(element, position: position, size: size).boolean)
        case .and(let a, let b):
            return .bool(a.evaluate(element, position: position, size: size).boolean && b.evaluate(element, position: position, size: size).boolean)
        case .compare(let a, let op, let b):
            let l = a.evaluate(element, position: position, size: size)
            let r = b.evaluate(element, position: position, size: size)
            let numeric: Bool = {
                if case .number = l { return true }
                if case .number = r { return true }
                return ["<", ">", "<=", ">="].contains(op)
            }()
            if numeric {
                let x = l.number, y = r.number
                switch op {
                case "=": return .bool(x == y)
                case "!=": return .bool(x != y)
                case "<": return .bool(x < y)
                case ">": return .bool(x > y)
                case "<=": return .bool(x <= y)
                default: return .bool(x >= y)
                }
            }
            // A node-set compares true when any member's string does.
            let lefts: [String] = { if case .strings(let s) = l { return s }; if case .nodes(let n) = l { return n.map { (try? $0.text()) ?? "" } }; return [l.string] }()
            let right = r.string
            return .bool(op == "!=" ? lefts.contains { $0 != right } : lefts.contains(right))
        case .function(let name, let args):
            let values = args.map { $0.evaluate(element, position: position, size: size) }
            func arg(_ i: Int) -> String { i < values.count ? values[i].string : "" }
            switch name {
            case "contains": return .bool(arg(1).isEmpty || arg(0).contains(arg(1)))
            case "starts-with": return .bool(arg(0).hasPrefix(arg(1)))
            case "ends-with": return .bool(arg(0).hasSuffix(arg(1)))
            case "not": return .bool(!(values.first?.boolean ?? false))
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "position": return .number(Double(position))
            case "last": return .number(Double(size))
            case "count":
                if case .nodes(let n) = values.first { return .number(Double(n.count)) }
                if case .strings(let s) = values.first { return .number(Double(s.count)) }
                return .number(0)
            case "string": return .string(values.isEmpty ? ((try? element.text()) ?? "") : arg(0))
            case "string-length": return .number(Double((values.isEmpty ? ((try? element.text()) ?? "") : arg(0)).count))
            case "normalize-space":
                let text = values.isEmpty ? ((try? element.text()) ?? "") : arg(0)
                return .string(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            case "concat": return .string(values.map(\.string).joined())
            case "number": return .number(values.first?.number ?? .nan)
            default: return .bool(false)
            }
        case .string(let s): return .string(s)
        case .number(let n): return .number(n)
        case .attribute(let name):
            return element.hasAttr(name) ? .strings([(try? element.attr(name)) ?? ""]) : .strings([])
        case .text:
            let own = element.textNodes().map { $0.text() }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return .strings(own)
        case .path(let parts):
            var nodes = [element]
            for (index, part) in parts.enumerated() {
                let isLast = index == parts.count - 1
                if isLast, part.hasPrefix("@") {
                    let name = String(part.dropFirst())
                    return .strings(nodes.filter { $0.hasAttr(name) }.map { (try? $0.attr(name)) ?? "" })
                }
                if isLast, part == "text()" {
                    return .strings(nodes.flatMap { $0.textNodes().map { $0.text() } })
                }
                if part == ".." { nodes = nodes.compactMap { $0.parent() }; continue }
                if part == "." { continue }
                nodes = nodes.flatMap { $0.children().array().filter { part == "*" || $0.tagName().lowercased() == part.lowercased() } }
            }
            return .nodes(nodes)
        }
    }

    // MARK: - Parsing

    static let knownFunctions: Set<String> = [
        "contains", "starts-with", "ends-with", "not", "true", "false", "position", "last", "count",
        "string", "string-length", "normalize-space", "concat", "number",
    ]

    static func parse(_ text: String) -> XPathExpression? {
        var parser = Parser(tokens: tokenize(text))
        guard let expression = parser.parseOr(), parser.index == parser.tokens.count else { return nil }
        return expression
    }

    private enum Token: Equatable {
        case name(String)      // identifiers, paths, @attr, text()
        case string(String)
        case number(Double)
        case op(String)        // = != < > <= >=
        case open, close, comma
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            if c == "'" || c == "\"" {
                var value = ""
                i += 1
                while i < chars.count, chars[i] != c { value.append(chars[i]); i += 1 }
                i += 1
                tokens.append(.string(value))
                continue
            }
            if c == "(" { tokens.append(.open); i += 1; continue }
            if c == ")" { tokens.append(.close); i += 1; continue }
            if c == "," { tokens.append(.comma); i += 1; continue }
            if c == "!" || c == "<" || c == ">" || c == "=" {
                if i + 1 < chars.count, chars[i + 1] == "=" { tokens.append(.op(String([c, "="]))); i += 2 } else { tokens.append(.op(String(c))); i += 1 }
                continue
            }
            if c.isNumber {
                var value = ""
                while i < chars.count, chars[i].isNumber || chars[i] == "." { value.append(chars[i]); i += 1 }
                tokens.append(.number(Double(value) ?? 0))
                continue
            }
            var name = ""
            while i < chars.count {
                let d = chars[i]
                if d.isLetter || d.isNumber || d == "-" || d == "_" || d == "@" || d == "/" || d == "." || d == "*" || d == ":" {
                    name.append(d); i += 1
                } else { break }
            }
            if name.isEmpty { i += 1; continue }
            // `text()` and `node()` are names with their empty call folded in.
            if (name == "text" || name.hasSuffix("/text")) && i + 1 < chars.count && chars[i] == "(" && chars[i + 1] == ")" {
                name += "()"; i += 2
            }
            tokens.append(.name(name))
        }
        return tokens
    }

    private struct Parser {
        let tokens: [Token]
        var index = 0

        mutating func parseOr() -> XPathExpression? {
            guard var left = parseAnd() else { return nil }
            while index < tokens.count, tokens[index] == .name("or") {
                index += 1
                guard let right = parseAnd() else { return nil }
                left = .or(left, right)
            }
            return left
        }

        mutating func parseAnd() -> XPathExpression? {
            guard var left = parseCompare() else { return nil }
            while index < tokens.count, tokens[index] == .name("and") {
                index += 1
                guard let right = parseCompare() else { return nil }
                left = .and(left, right)
            }
            return left
        }

        mutating func parseCompare() -> XPathExpression? {
            guard let left = parsePrimary() else { return nil }
            if index < tokens.count, case .op(let op) = tokens[index] {
                index += 1
                guard let right = parsePrimary() else { return nil }
                return .compare(left, op, right)
            }
            return left
        }

        mutating func parsePrimary() -> XPathExpression? {
            guard index < tokens.count else { return nil }
            let token = tokens[index]
            index += 1
            switch token {
            case .open:
                guard let inner = parseOr(), index < tokens.count, tokens[index] == .close else { return nil }
                index += 1
                return inner
            case .string(let s): return .string(s)
            case .number(let n): return .number(n)
            case .name(let name):
                if index < tokens.count, tokens[index] == .open {
                    // Unknown functions fail the parse (-> notYetImplemented) instead of quietly
                    // evaluating to false.
                    guard XPathExpression.knownFunctions.contains(name) else { return nil }
                    index += 1
                    var args: [XPathExpression] = []
                    if index < tokens.count, tokens[index] == .close { index += 1; return .function(name, args) }
                    while true {
                        guard let arg = parseOr() else { return nil }
                        args.append(arg)
                        guard index < tokens.count else { return nil }
                        if tokens[index] == .comma { index += 1; continue }
                        if tokens[index] == .close { index += 1; break }
                        return nil
                    }
                    return .function(name, args)
                }
                if name == "text()" { return .text }
                if name.hasPrefix("@"), !name.contains("/") { return .attribute(String(name.dropFirst())) }
                let parts = name.split(separator: "/").map(String.init)
                return parts.isEmpty ? nil : .path(parts)
            default:
                return nil
            }
        }
    }
}
