import Foundation

/// Regex replace with a time limit -- ReDoS protection for user-supplied purification rules. A
/// pattern like `(a+)+$` backtracks exponentially on the right input; `NSRegularExpression` has no
/// timeout of its own, so one bad rule from an imported rule file could hang chapter rendering for
/// minutes. `.reportProgress` makes ICU call the enumeration block periodically even while it's
/// still searching for the next match, which is what lets this check the clock and abort mid-match
/// (verified on both Windows Foundation and Apple's).
enum TimedRegexReplace {
    /// Generous for any sane rule over a whole chapter, short enough that a runaway one costs a
    /// noticeable pause rather than a frozen reader.
    static let defaultLimit: TimeInterval = 1.0

    enum Outcome: Equatable {
        case replaced(String, matched: Bool)
        case timedOut
    }

    static func replace(
        _ regex: NSRegularExpression, in text: String, template: String, limit: TimeInterval = defaultLimit
    ) -> Outcome {
        let ns = text as NSString
        let deadline = Date().addingTimeInterval(limit)
        var pieces: [String] = []
        var lastEnd = 0
        var matched = false
        var timedOut = false
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(location: 0, length: ns.length)) { result, _, stop in
            if Date() > deadline {
                timedOut = true
                stop.pointee = true
                return
            }
            guard let result else { return }  // progress-only callback
            matched = true
            pieces.append(ns.substring(with: NSRange(location: lastEnd, length: result.range.location - lastEnd)))
            pieces.append(regex.replacementString(for: result, in: text, offset: 0, template: template))
            lastEnd = result.range.location + result.range.length
        }
        if timedOut { return .timedOut }
        guard matched else { return .replaced(text, matched: false) }
        pieces.append(ns.substring(from: lastEnd))
        return .replaced(pieces.joined(), matched: true)
    }

    /// All matches, or nil if the time limit ran out first -- for the other places user-written
    /// patterns run (highlight rules, TXT split rules, full-text search, tag-group rules).
    static func matches(
        _ regex: NSRegularExpression, in text: String, limit: TimeInterval = defaultLimit
    ) -> [NSTextCheckingResult]? {
        var results: [NSTextCheckingResult] = []
        var timedOut = false
        let deadline = Date().addingTimeInterval(limit)
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(location: 0, length: (text as NSString).length)) { result, _, stop in
            if Date() > deadline {
                timedOut = true
                stop.pointee = true
                return
            }
            if let result { results.append(result) }
        }
        return timedOut ? nil : results
    }

    enum FirstMatch {
        case found(NSTextCheckingResult)
        case none
        case timedOut
    }

    static func firstMatch(_ regex: NSRegularExpression, in text: String, limit: TimeInterval = defaultLimit) -> FirstMatch {
        var found: NSTextCheckingResult?
        var timedOut = false
        let deadline = Date().addingTimeInterval(limit)
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(location: 0, length: (text as NSString).length)) { result, _, stop in
            if let result {
                found = result
                stop.pointee = true
            } else if Date() > deadline {
                timedOut = true
                stop.pointee = true
            }
        }
        if let found { return .found(found) }
        return timedOut ? .timedOut : .none
    }
}
