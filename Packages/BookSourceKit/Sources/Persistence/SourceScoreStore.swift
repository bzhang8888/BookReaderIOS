import Foundation

/// Thumbs-up/down for "this book on this source", from the change-source screen -- Legado's
/// `SourceConfig.setBookScore`/`getBookScore`/`getSourceScore`. Each (source, book) pair holds -1, 0
/// or +1; a source's own score is the running sum of its pairs, so a source the user keeps
/// up-voting floats to the top for *other* books too.
public actor SourceScoreStore {
    struct Scores: Codable, Equatable {
        var bookScores: [String: Int] = [:]
        var sourceScores: [String: Int] = [:]
    }

    private let store: JSONFileStore<Scores>
    private var cache: Scores?

    public init(fileURL: URL) {
        store = JSONFileStore(fileURL: fileURL)
    }

    static func bookKey(origin: String, name: String, author: String?) -> String {
        "\(origin)_\(name)_\(author ?? "")"
    }

    private func load() async -> Scores {
        if let cache { return cache }
        let loaded = (try? await store.load()) ?? Scores()
        cache = loaded
        return loaded
    }

    /// `score` is clamped to -1...1. Replacing an earlier vote adjusts the source total by the
    /// difference, so re-voting never double-counts (Legado's `newScore = score - preScore`).
    public func setBookScore(origin: String, name: String, author: String?, score: Int) async throws {
        var scores = await load()
        let key = Self.bookKey(origin: origin, name: name, author: author)
        let clamped = max(-1, min(1, score))
        let previous = scores.bookScores[key] ?? 0
        scores.sourceScores[origin, default: 0] += clamped - previous
        if clamped == 0 {
            scores.bookScores.removeValue(forKey: key)
        } else {
            scores.bookScores[key] = clamped
        }
        cache = scores
        try await store.save(scores)
    }

    public func bookScore(origin: String, name: String, author: String?) async -> Int {
        await load().bookScores[Self.bookKey(origin: origin, name: name, author: author)] ?? 0
    }

    public func sourceScore(origin: String) async -> Int {
        await load().sourceScores[origin] ?? 0
    }

    /// Everything the ranking needs for one screen, in one actor hop.
    public func snapshot(origins: [String], name: String, author: String?) async -> (book: [String: Int], source: [String: Int]) {
        let scores = await load()
        var book: [String: Int] = [:]
        var source: [String: Int] = [:]
        for origin in origins {
            book[origin] = scores.bookScores[Self.bookKey(origin: origin, name: name, author: author)] ?? 0
            source[origin] = scores.sourceScores[origin] ?? 0
        }
        return (book, source)
    }
}
