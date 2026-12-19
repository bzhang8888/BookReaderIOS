import Foundation

/// Plain-text payload for `BookDetailView`'s "分享" action. Legado's own `menu_share_it` sends
/// `bookUrl#<Book JSON>`, which only another Legado install can parse back -- this app's book model
/// isn't Legado's `Book` JSON, so mimicking that envelope wouldn't round-trip into Legado anyway.
/// A human-readable "《书名》 作者 + 网址" is what's actually useful pasted into a chat app.
public enum BookShareText {
    public static func make(name: String, author: String?, bookUrl: String) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAuthor = author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var headline = trimmedName.isEmpty ? "" : "《\(trimmedName)》"
        if !trimmedAuthor.isEmpty {
            headline += headline.isEmpty ? trimmedAuthor : " \(trimmedAuthor)"
        }
        return headline.isEmpty ? bookUrl : "\(headline)\n\(bookUrl)"
    }
}
