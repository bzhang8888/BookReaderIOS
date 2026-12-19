import Foundation

/// Native fast path for the `{{ }}` expressions almost every real search URL uses -- a bare
/// binding (`{{key}}`, `{{page}}`) or integer arithmetic on `page` (`{{(page-1)*20}}`) -- so they
/// don't need a JavaScriptCore round trip (and so they also work where JS isn't available at all,
/// which is what lets the offline source checker run on Windows). Returns `nil` for anything else,
/// and the caller falls back to real JS; results are identical to what JS would produce, so a
/// fractional division result (which JS would print as `0.5`) is also left to JS.
enum SimpleTemplateExpression {
    static func evaluate(_ expression: String, bindings: [String: String]) -> String? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = bindings[trimmed] { return value }
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-*/() ".contains($0)) }) else {
            return nil
        }
        var parser = Parser(tokens: tokenize(trimmed), bindings: bindings)
        guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite,
              value == value.rounded(), abs(value) < 1e15 else {
            return nil
        }
        return String(Int64(value))
    }

    private enum Token: Equatable {
        case number(Double)
        case identifier(String)
        case symbol(Character)
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            if char == " " {
                index = text.index(after: index)
            } else if char.isNumber {
                var end = index
                while end < text.endIndex, text[end].isNumber { end = text.index(after: end) }
                tokens.append(.number(Double(text[index..<end]) ?? .nan))
                index = end
            } else if char.isLetter {
                var end = index
                while end < text.endIndex, text[end].isLetter || text[end].isNumber { end = text.index(after: end) }
                tokens.append(.identifier(String(text[index..<end])))
                index = end
            } else {
                tokens.append(.symbol(char))
                index = text.index(after: index)
            }
        }
        return tokens
    }

    /// expression := term (('+'|'-') term)* ; term := factor (('*'|'/') factor)* ;
    /// factor := number | numeric binding | '(' expression ')' | '-' factor
    private struct Parser {
        var tokens: [Token]
        var bindings: [String: String]
        var position = 0

        var isAtEnd: Bool { position == tokens.count }

        mutating func parseExpression() -> Double? {
            guard var value = parseTerm() else { return nil }
            while position < tokens.count, case .symbol(let op) = tokens[position], op == "+" || op == "-" {
                position += 1
                guard let rhs = parseTerm() else { return nil }
                value = op == "+" ? value + rhs : value - rhs
            }
            return value
        }

        mutating func parseTerm() -> Double? {
            guard var value = parseFactor() else { return nil }
            while position < tokens.count, case .symbol(let op) = tokens[position], op == "*" || op == "/" {
                position += 1
                guard let rhs = parseFactor() else { return nil }
                if op == "/" {
                    guard rhs != 0 else { return nil }
                    value /= rhs
                } else {
                    value *= rhs
                }
            }
            return value
        }

        mutating func parseFactor() -> Double? {
            guard position < tokens.count else { return nil }
            let token = tokens[position]
            position += 1
            switch token {
            case .number(let value):
                return value.isNaN ? nil : value
            case .identifier(let name):
                // Only `page` (bound as a number in JS too) takes part in arithmetic: `key` is a
                // string in JS, so `key + 1` concatenates even for a numeric keyword -- left to JS.
                guard name == "page", let raw = bindings[name], let value = Double(raw) else { return nil }
                return value
            case .symbol("("):
                guard let value = parseExpression(), position < tokens.count, tokens[position] == .symbol(")") else { return nil }
                position += 1
                return value
            case .symbol("-"):
                return parseFactor().map { -$0 }
            case .symbol:
                return nil
            }
        }
    }
}
