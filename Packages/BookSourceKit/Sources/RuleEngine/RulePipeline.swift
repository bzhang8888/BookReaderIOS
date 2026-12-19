import Foundation
import SwiftSoup

/// One piece of a rule string after splitting off its JS: Legado's `AnalyzeRule.splitSourceRule`
/// cuts a rule at every `<js>...</js>` block and at a trailing `@js:` (which runs to the end), and
/// runs the pieces left to right, each one getting the previous piece's output.
public enum RuleSegment: Equatable {
    case rule(String)
    case js(String)
}

public enum RuleSegmenter {
    private static let jsPattern = try! NSRegularExpression(
        pattern: #"<js>([\s\S]*?)</js>|@js:([\s\S]*)$"#, options: [.caseInsensitive]
    )

    public static func split(_ rule: String) -> [RuleSegment] {
        let ns = rule as NSString
        var segments: [RuleSegment] = []
        var cursor = 0
        for match in jsPattern.matches(in: rule, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor {
                appendRule(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), to: &segments)
            }
            let bodyRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            let body = bodyRange.location != NSNotFound ? ns.substring(with: bodyRange) : ""
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                segments.append(.js(body))
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            appendRule(ns.substring(from: cursor), to: &segments)
        }
        return segments
    }

    public static func containsJS(_ rule: String) -> Bool {
        split(rule).contains { if case .js = $0 { return true } else { return false } }
    }

    private static func appendRule(_ text: String, to segments: inout [RuleSegment]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { segments.append(.rule(trimmed)) }
    }
}

/// What flows between pipeline segments: the original content, the strings a rule produced, or
/// whatever a JS segment returned (String / NSNumber / [Any] / [String: Any] / nil).
enum PipelineValue {
    case content(RuleContent)
    case strings([String])
    /// What a list rule's plain piece matched (Legado's `getElements`): handed on to JS as a list
    /// of element objects, not as text.
    case items([RuleContent])
    case js(Any?)

    func asContent(baseURL: String) throws -> RuleContent {
        switch self {
        case .content(let content):
            return content
        case .strings(let strings):
            return try RuleContent.parse(body: strings.joined(separator: "\n"), baseURL: baseURL)
        case .items(let items):
            if items.count == 1 { return items[0] }
            if items.allSatisfy({ if case .html = $0 { return true } else { return false } }) {
                let merged = Elements()
                for case .html(let elements) in items { for element in elements.array() { merged.add(element) } }
                return .html(merged)
            }
            return try RuleContent.parse(body: items.map { (try? $0.rawText()) ?? "" }.joined(separator: "\n"), baseURL: baseURL)
        case .js(let value):
            switch value {
            case let string as String:
                return try RuleContent.parse(body: string, baseURL: baseURL)
            case let dict as [String: Any]:
                return .json(JSONValue(any: dict))
            case let array as [Any]:
                return .json(JSONValue(any: array))
            case nil:
                return try RuleContent.parse(body: "", baseURL: baseURL)
            default:
                return try RuleContent.parse(body: PipelineValue.string(from: value), baseURL: baseURL)
            }
        }
    }

    func asStrings() -> [String] {
        switch self {
        case .content(let content):
            return [(try? content.rawText()) ?? ""]
        case .strings(let strings):
            return strings
        case .items(let items):
            return items.map { (try? $0.rawText()) ?? "" }
        case .js(let value):
            switch value {
            case nil: return []
            case let array as [Any]: return array.map(PipelineValue.string(from:))
            default: return [PipelineValue.string(from: value)]
            }
        }
    }

    /// JS's `String(x)` view of a bridged value; objects/arrays become JSON text.
    static func string(from value: Any?) -> String {
        switch value {
        case nil: return ""
        case let string as String: return string
        case let number as NSNumber:
            if String(cString: number.objCType) == "c" { return number.boolValue ? "true" : "false" }
            let double = number.doubleValue
            if double == double.rounded(), abs(double) < 1e15 { return String(Int64(double)) }
            return "\(double)"
        case let object where JSONSerialization.isValidJSONObject(object as Any):
            let data = try? JSONSerialization.data(withJSONObject: object as Any)
            return data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        default:
            return "\(value!)"
        }
    }
}

/// A list rule's matched items on their way into JS, where `JSEvaluator` turns each one into an
/// element object (HTML) or a plain object (JSON).
struct JSItemList {
    let items: [RuleContent]
}

extension JSONValue {
    /// The Foundation form (`[String: Any]`, `[Any]`, `String`, `NSNumber`, `NSNull`) for handing
    /// a JSON item to JS as a real object.
    public var foundationValue: Any {
        switch self {
        case .object(let dict): return dict.mapValues(\.foundationValue)
        case .array(let array): return array.map(\.foundationValue)
        case .string(let string): return string
        case .number(let number): return NSNumber(value: number)
        case .bool(let bool): return NSNumber(value: bool)
        case .null: return NSNull()
        }
    }
}

extension RuleEngine {
    // MARK: - Pipeline (JS segments)

    /// - Parameter asList: Legado's getStringList vs getString: for a single value, several
    ///   results reach the next JS piece joined with "\n" (as one string), not as an array.
    static func runStringPipeline(
        _ rule: String, content: RuleContent, context: RuleEvaluationContext?, asList: Bool = true
    ) throws -> [String] {
        let segments = RuleSegmenter.split(rule)
        if segments.isEmpty { return [] }
        if segments.count == 1, case .rule(let single) = segments[0] {
            return try evaluateRuleSegment(single, content: content, context: context)
        }
        let ctx = context ?? RuleEvaluationContext(baseURL: "")
        let saved = ctx.currentContent
        ctx.currentContent = content
        defer { ctx.currentContent = saved }

        var current = PipelineValue.content(content)
        for segment in segments {
            if !asList, case .strings(let strings) = current, strings.count > 1 {
                current = .strings([strings.joined(separator: "\n")])
            }
            current = try step(segment, current: current, original: content, context: ctx)
        }
        return current.asStrings()
    }

    static func runItemPipeline(_ rule: String, content: RuleContent, context: RuleEvaluationContext?) throws -> [RuleContent] {
        let segments = RuleSegmenter.split(rule)
        if segments.isEmpty { return [] }
        if segments.count == 1, case .rule(let single) = segments[0] {
            let prepared = try prepareRule(single, content: content, context: context)
            return try plainExtractItems(prepared, from: content)
        }
        let ctx = context ?? RuleEvaluationContext(baseURL: "")
        let saved = ctx.currentContent
        ctx.currentContent = content
        defer { ctx.currentContent = saved }

        var current = PipelineValue.content(content)
        for (index, segment) in segments.enumerated() {
            if index == segments.count - 1, case .rule(let last) = segment {
                let base = try current.asContent(baseURL: ctx.baseURL)
                let prepared = try prepareRule(last, content: base, context: ctx)
                return try plainExtractItems(prepared, from: base)
            }
            if case .rule(let rule) = segment, !rule.hasPrefix("##") {
                // Legado's getElements: a list rule's plain pieces pass *elements* on to the next
                // JS piece (`result.toArray()`, `a.attr(...)`), not their text.
                let base = try current.asContent(baseURL: ctx.baseURL)
                let prepared = try prepareRule(rule, content: base, context: ctx)
                current = .items(try plainExtractItems(prepared, from: base))
                continue
            }
            current = try step(segment, current: current, original: content, context: ctx)
        }
        return try items(from: current, baseURL: ctx.baseURL)
    }

    private static func step(
        _ segment: RuleSegment, current: PipelineValue, original: RuleContent, context: RuleEvaluationContext
    ) throws -> PipelineValue {
        switch segment {
        case .rule(let rule):
            // A bare `##regex##replacement` after JS just purifies the strings JS produced.
            if rule.hasPrefix("##") {
                let (_, suffix) = RegexSuffixParser.extract(from: rule)
                guard let suffix else { return current }
                return .strings(current.asStrings().map { RegexSuffixParser.apply(suffix, to: $0) })
            }
            let base = try current.asContent(baseURL: context.baseURL)
            return .strings(try evaluateRuleSegment(rule, content: base, context: context))
        case .js(let rawCode):
            // Legado's SourceRule splits `##` off every piece, JS included: the code is what comes
            // before the first `##`, and the rest is a regex purification applied to its result
            // (`@js:result.replace(...)\n##(章)(\S+)##$1 $2`). A piece that is only `##...` just
            // purifies the current text.
            var code = rawCode
            var suffix: RegexSuffix?
            if let split = rawCode.range(of: "##") {
                code = String(rawCode[rawCode.startIndex..<split.lowerBound])
                suffix = RegexSuffixParser.extract(from: String(rawCode[split.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)).suffix
            }
            if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let suffix else { return current }
                return .strings(current.asStrings().map { RegexSuffixParser.apply(suffix, to: $0) })
            }
            // Legado fills `{{ }}` (and `@get`) in JS source before running it, e.g.
            // `params={'id':{{$.id}}}` -- the value is pasted into the code as text.
            let source = code.contains("{{") ? try fillTemplate(code, content: original, context: context) : code
            let value = PipelineValue.js(try evaluateJS(source, input: current, context: context))
            guard let suffix else { return value }
            return .strings(value.asStrings().map { RegexSuffixParser.apply(suffix, to: $0) })
        }
    }

    /// A JS result turned into list items: arrays item by item (objects as JSON, strings parsed
    /// as JSON or HTML), a JSON-array string as its elements, anything else as one item.
    private static func items(from value: PipelineValue, baseURL: String) throws -> [RuleContent] {
        func item(_ element: Any) throws -> RuleContent {
            switch element {
            case let string as String:
                return try RuleContent.parse(body: string, baseURL: baseURL)
            case let dict as [String: Any]:
                return .json(JSONValue(any: dict))
            case let array as [Any]:
                return .json(JSONValue(any: array))
            default:
                return .json(JSONValue(any: element))
            }
        }
        switch value {
        case .js(let array as [Any]):
            return try array.map(item)
        case .strings(let strings):
            return try strings.map(item)
        case .items(let items):
            return items
        default:
            let content = try value.asContent(baseURL: baseURL)
            if case .json(.array(let elements)) = content {
                return elements.map { .json($0) }
            }
            return [content]
        }
    }

    // MARK: - JS

    static func evaluateJS(_ code: String, input: PipelineValue, context: RuleEvaluationContext) throws -> Any? {
        #if canImport(JavaScriptCore)
        return try context.jsEvaluator.evaluate(code, result: jsInput(input, context: context))
        #else
        throw RuleEngineError.notYetImplemented(
            "JavaScriptCore is unavailable on this platform (needs macOS/iOS) — cannot evaluate JS rules here"
        )
        #endif
    }

    /// `result` as JS sees it: the raw page text for a whole page (scripts `JSON.parse(result)`
    /// it), an element's HTML or a JSON item as a real object for list items.
    static func jsInput(_ value: PipelineValue, context: RuleEvaluationContext) -> Any? {
        switch value {
        case .content(let content):
            switch content {
            case .html(let elements):
                if elements.count == 1, elements.first() is Document {
                    return context.rawBody ?? ((try? elements.outerHtml()) ?? "")
                }
                return (try? elements.outerHtml()) ?? ""
            case .json(let json):
                if let raw = context.rawBody, context.pageJSON == json { return raw }
                return json.foundationValue
            case .regexRow(let row):
                return row
            }
        case .strings(let strings):
            return strings.count == 1 ? strings[0] : strings
        case .items(let items):
            return JSItemList(items: items)
        case .js(let value):
            return value
        }
    }

    /// `src` as JS sees it: the raw page for page-level rules, the current item (its HTML, or its
    /// JSON text) while a list item's fields are being read -- Legado binds `src` to the content
    /// the rule is running against.
    static func jsSource(_ context: RuleEvaluationContext) -> String {
        guard let content = context.currentContent else { return context.rawBody ?? "" }
        switch content {
        case .html(let elements):
            if elements.count == 1, elements.first() is Document { return context.rawBody ?? ((try? elements.outerHtml()) ?? "") }
            return (try? elements.outerHtml()) ?? ""
        case .json(let json):
            if context.pageJSON == json { return context.rawBody ?? "" }
            return PipelineValue.string(from: json.foundationValue)
        case .regexRow(let row):
            return row.first ?? ""
        }
    }

    // MARK: - Templates, @put / @get

    /// Rule text after `@put:{...}` has been stored and `@get:{key}` substituted.
    static func prepareRule(_ rule: String, content: RuleContent, context: RuleEvaluationContext?) throws -> String {
        var text = rule
        if text.range(of: "@put:", options: .caseInsensitive) != nil {
            text = try applyPut(text, content: content, context: context)
        }
        // In a `{{ }}` template, `@get` is resolved per piece by `fillTemplate` (it may sit inside
        // the braces, `{{@get:{bid}}}`).
        if !text.contains("{{"), text.range(of: "@get:", options: .caseInsensitive) != nil {
            text = applyGet(text, context: context)
        }
        return text
    }

    /// One non-JS rule piece: `@put`/`@get`, then either a `{{ }}`/`{$.path}` template (literal
    /// text with the placeholders filled in -- Legado treats such a rule as a template string) or
    /// an ordinary rule.
    static func evaluateRuleSegment(_ rule: String, content: RuleContent, context: RuleEvaluationContext?) throws -> [String] {
        // A rule that is nothing but `@get:{name}` is the stored value itself.
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = getPattern.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
           match.range.location == 0, match.range.length == (trimmed as NSString).length {
            return [applyGet(trimmed, context: context)]
        }
        let prepared = try prepareRule(rule, content: content, context: context)
        if prepared.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
        if prepared.contains("{{") {
            return [try fillTemplate(prepared, content: content, context: context)]
        }
        if prepared.contains("{$.") || prepared.contains("{$[") {
            return [fillJSONTemplate(prepared, content: content)]
        }
        return try plainExtractStringList(prepared, from: content)
    }

    /// Inside `{{ }}`: a rule when it starts like one (`@`, `$.`, `$[`, `//`), otherwise JS --
    /// Legado's `isRule` check.
    static func fillTemplate(_ template: String, content: RuleContent, context: RuleEvaluationContext?) throws -> String {
        var result = ""
        var remainder = Substring(template)
        while let open = remainder.range(of: "{{") {
            result += applyGet(String(remainder[remainder.startIndex..<open.lowerBound]), context: context)
            let after = remainder[open.upperBound...]
            guard let close = TemplateScanner.closingBraces(in: after) else {
                result += applyGet(String(remainder[open.lowerBound...]), context: context)
                return result
            }
            let expression = String(after[after.startIndex..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if isRuleExpression(expression) {
                result += try runStringPipeline(expression, content: content, context: context).first ?? ""
            } else if let ctx = context, let bound = templateBinding(expression, context: ctx) {
                result += bound
            } else {
                let ctx = context ?? RuleEvaluationContext(baseURL: "")
                let saved = ctx.currentContent
                ctx.currentContent = content
                defer { ctx.currentContent = saved }
                result += PipelineValue.string(from: try evaluateJS(expression, input: .content(content), context: ctx))
            }
            remainder = after[close.upperBound...]
        }
        result += applyGet(String(remainder), context: context)
        return result
    }

    static func isRuleExpression(_ expression: String) -> Bool {
        expression.hasPrefix("@") || expression.hasPrefix("$.") || expression.hasPrefix("$[") || expression.hasPrefix("//")
    }

    /// Plain names a template can read without JS: `key`, `page`, `baseUrl`.
    private static func templateBinding(_ expression: String, context: RuleEvaluationContext) -> String? {
        switch expression {
        case "key": return context.key
        case "page": return context.page.map(String.init)
        case "baseUrl": return context.baseURL
        default: return nil
        }
    }

    /// `{$.path}` -> the path's first value in JSON content ("" otherwise).
    static func fillJSONTemplate(_ template: String, content: RuleContent) -> String {
        var result = ""
        var chars = Substring(template)
        while let open = chars.range(of: "{$") {
            result += chars[chars.startIndex..<open.lowerBound]
            var depth = 0
            var end: String.Index?
            var index = open.lowerBound
            while index < chars.endIndex {
                let c = chars[index]
                if c == "{" { depth += 1 }
                if c == "}" {
                    depth -= 1
                    if depth == 0 { end = index; break }
                }
                index = chars.index(after: index)
            }
            guard let end else {
                result += chars[open.lowerBound...]
                return result
            }
            let path = String(chars[chars.index(after: open.lowerBound)..<end])
            if case .json(let root) = content {
                result += JSONPathEvaluator.extractStrings(path, from: root).first ?? ""
            }
            chars = chars[chars.index(after: end)...]
        }
        result += chars
        return result
    }

    private static let putPattern = try! NSRegularExpression(pattern: #"@put:(\{[^}]*\})"#, options: [.caseInsensitive])
    private static let getPattern = try! NSRegularExpression(pattern: #"@get:\{([^}]+)\}"#, options: [.caseInsensitive])

    /// `@put:{name:"rule", ...}` -- each rule evaluated against the current content and stored,
    /// then removed from the rule text.
    static func applyPut(_ rule: String, content: RuleContent, context: RuleEvaluationContext?) throws -> String {
        let ns = rule as NSString
        var output = rule
        for match in putPattern.matches(in: rule, range: NSRange(location: 0, length: ns.length)).reversed() {
            let body = ns.substring(with: match.range(at: 1))
            for (name, valueRule) in parsePutMap(body) {
                let value = try runStringPipeline(valueRule, content: content, context: context).first ?? ""
                let scope = context?.variableScope ?? "rule:"
                (context?.variables ?? .shared).put(name, value, scope: scope)
            }
            output = (output as NSString).replacingCharacters(in: match.range, with: "")
        }
        return output
    }

    static func applyGet(_ rule: String, context: RuleEvaluationContext?) -> String {
        let ns = rule as NSString
        var output = rule
        for match in getPattern.matches(in: rule, range: NSRange(location: 0, length: ns.length)).reversed() {
            let name = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            let scope = context?.variableScope ?? "rule:"
            let value = (context?.variables ?? .shared).get(name, scope: scope) ?? ""
            output = (output as NSString).replacingCharacters(in: match.range, with: value)
        }
        return output
    }

    /// `{a:"$.x", "b":"class.y@text"}` -- JSON when it is JSON, otherwise `name:"rule"` pairs
    /// with unquoted names, which real sources commonly write.
    static func parsePutMap(_ body: String) -> [(String, String)] {
        if let data = body.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object.compactMap { key, value in (value as? String).map { (key, $0) } }.sorted { $0.0 < $1.0 }
        }
        let pairPattern = try! NSRegularExpression(pattern: #"["']?(\w+)["']?\s*:\s*"((?:[^"\\]|\\.)*)""#)
        let ns = body as NSString
        return pairPattern.matches(in: body, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range(at: 1)), ns.substring(with: $0.range(at: 2)))
        }
    }
}

extension RuleEvaluationContext {
    /// `rawBody` parsed as JSON, once -- how `jsInput` tells "the whole JSON page" (handed to JS
    /// as raw text) from a JSON list item (handed over as an object).
    var pageJSON: JSONValue? {
        if let cached = cachedPageJSON { return cached }
        guard let rawBody, JSONContentSniffer.isJSON(rawBody), let parsed = try? JSONValue.parse(rawBody) else { return nil }
        cachedPageJSON = parsed
        return parsed
    }
}

extension RuleEngine {
    /// Static check of one rule field: the first problem this platform would hit running it, or
    /// `nil`. JS pieces only count as a problem where JavaScriptCore isn't available.
    public static func syntaxIssue(_ rule: String) -> RuleEngineError? {
        for segment in RuleSegmenter.split(rule) {
            switch segment {
            case .js:
                if !JSRuntime.isAvailable {
                    return .notYetImplemented("<js>/@js: pipeline segments need JavaScriptCore")
                }
            case .rule(let piece):
                if piece.range(of: "@webjs:", options: .caseInsensitive) != nil { return .unsupportedFeature(.webJs) }
                var text = piece
                let putPattern = try! NSRegularExpression(pattern: #"@put:\{[^}]*\}"#, options: [.caseInsensitive])
                text = putPattern.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
                let getPattern = try! NSRegularExpression(pattern: #"@get:\{[^}]+\}"#, options: [.caseInsensitive])
                text = getPattern.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "x")
                if text.hasPrefix("##") { continue }
                if text.contains("{{") {
                    if let issue = templateIssue(text) { return issue }
                    continue
                }
                if text.contains("{$.") || text.contains("{$[") { continue }
                if text.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                do {
                    _ = try RuleStringParser.parse(text)
                } catch let error as RuleEngineError {
                    return error
                } catch {
                    return .invalidRule("\(error)")
                }
            }
        }
        return nil
    }

    private static func templateIssue(_ template: String) -> RuleEngineError? {
        var remainder = Substring(template)
        while let open = remainder.range(of: "{{") {
            let after = remainder[open.upperBound...]
            guard let close = TemplateScanner.closingBraces(in: after) else { return nil }
            let expression = String(after[after.startIndex..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if isRuleExpression(expression) {
                if let issue = syntaxIssue(expression) { return issue }
            } else if !["key", "page", "baseUrl"].contains(expression), !JSRuntime.isAvailable {
                return .notYetImplemented("Embedded {{ }} JS needs JavaScriptCore")
            }
            remainder = after[close.upperBound...]
        }
        return nil
    }
}

/// Finds the `}}` that closes a `{{` template, skipping braces nested inside it
/// (`{{@get:{bid}}}`, `{{ {a:1}.a }}`) and braces inside JS string literals.
public enum TemplateScanner {
    public static func closingBraces(in text: Substring) -> Range<String.Index>? {
        var depth = 0
        var quote: Character?
        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            if let open = quote {
                if char == "\\" {
                    index = text.index(after: index)
                } else if char == open {
                    quote = nil
                }
            } else if char == "'" || char == "\"" || char == "`" {
                quote = char
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                if depth > 0 {
                    depth -= 1
                } else {
                    let next = text.index(after: index)
                    if next < text.endIndex, text[next] == "}" {
                        return index..<text.index(after: next)
                    }
                }
            }
            if index < text.endIndex { index = text.index(after: index) }
        }
        return nil
    }
}

extension RuleEngine {
    /// Evaluates one JS expression (a `{{ }}` body in a URL) with the context's bindings and
    /// bridge, as text.
    public static func evaluateExpression(_ code: String, context: RuleEvaluationContext) throws -> String {
        PipelineValue.string(from: try evaluateJS(code, input: .js(nil), context: context))
    }
}
