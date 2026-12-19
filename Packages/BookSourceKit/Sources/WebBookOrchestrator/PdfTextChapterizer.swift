import Foundation

/// Turns per-page text pulled out of a PDF (PDFKit's `PDFPage.string`, in the app target) into
/// reader chapters. Lives in the package so the heuristics are testable on Windows -- only the
/// actual PDFKit extraction is app-side.
///
/// Two problems specific to PDF text that a .txt import doesn't have:
/// 1. Hard line breaks at every *visual* line end, not just paragraph ends. Lines are re-joined
///    unless the previous one ends a sentence, the next one is indented (Chinese paragraphs start
///    with full-width spaces), or either one is a chapter heading.
/// 2. Running page numbers on their own line ("12", "- 12 -", "第 12 页"), which are dropped.
/// After that the text goes through the same `TxtChapterSplitter` rules as a TXT import; if no
/// chapter headings are found, the book is chunked by page ranges instead of being one giant
/// chapter.
public enum PdfTextChapterizer {
    public static func chapters(
        pageTexts: [String], rules: [String], fallbackTitle: String, pagesPerChunk: Int = 10
    ) -> [TxtChapterSplitter.Chapter] {
        let headingPatterns = (rules + [TxtChapterSplitter.defaultPattern]).compactMap {
            try? NSRegularExpression(pattern: $0, options: [.anchorsMatchLines])
        }
        let pages = pageTexts.map { reflow($0, headingPatterns: headingPatterns) }
        let fullText = pages.filter { !$0.isEmpty }.joined(separator: "\n")
        guard !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        let split = TxtChapterSplitter.splitTryingRules(fullText, rules: rules, fallbackTitle: fallbackTitle)
        if split.count > 1 || pages.count <= pagesPerChunk { return split }

        var chunks: [TxtChapterSplitter.Chapter] = []
        var start = 0
        while start < pages.count {
            let end = min(start + pagesPerChunk, pages.count)
            let text = pages[start..<end].filter { !$0.isEmpty }.joined(separator: "\n")
            if !text.isEmpty {
                chunks.append(TxtChapterSplitter.Chapter(title: "第 \(start + 1)–\(end) 页", text: text))
            }
            start = end
        }
        return chunks
    }

    private static let sentenceEnders: Set<Character> = [
        "。", "！", "？", "…", "”", "」", "』", "）", "：", "；", ".", "!", "?", ":", ";", "\"", "'", ")"
    ]
    private static let pageNumberPattern = try! NSRegularExpression(
        pattern: #"^\s*(?:[-–—]\s*)?(?:第\s*)?\d{1,4}(?:\s*页)?(?:\s*[-–—])?\s*$"#
    )

    static func reflow(_ pageText: String, headingPatterns: [NSRegularExpression]) -> String {
        var paragraphs: [String] = []
        var previousIsHeading = false
        for rawLine in pageText.components(separatedBy: .newlines) {
            let isIndented = rawLine.hasPrefix("　") || rawLine.hasPrefix("  ") || rawLine.hasPrefix("\t")
            let line = rawLine.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "　")))
            guard !line.isEmpty, !matches(pageNumberPattern, line) else { continue }
            let isHeading = headingPatterns.contains { matches($0, line) }

            if let last = paragraphs.last, !isHeading, !previousIsHeading, !isIndented,
               let lastChar = last.last, !sentenceEnders.contains(lastChar) {
                paragraphs[paragraphs.count - 1] = join(last, line)
            } else {
                paragraphs.append(line)
            }
            previousIsHeading = isHeading
        }
        return paragraphs.joined(separator: "\n")
    }

    /// CJK text has no spaces between words, so a line broken mid-sentence re-joins directly;
    /// Latin text needs the space the line break replaced (unless it was a hyphenated break).
    private static func join(_ a: String, _ b: String) -> String {
        guard let lastScalar = a.unicodeScalars.last, let firstScalar = b.unicodeScalars.first else { return a + b }
        if lastScalar == "-", a.count > 1 { return String(a.dropLast()) + b }
        let isLatin: (Unicode.Scalar) -> Bool = { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == ",") }
        return isLatin(lastScalar) && isLatin(firstScalar) ? a + " " + b : a + b
    }

    private static func matches(_ regex: NSRegularExpression, _ line: String) -> Bool {
        regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }
}
