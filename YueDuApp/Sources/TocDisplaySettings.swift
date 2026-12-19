import Foundation

/// `@AppStorage` keys for TOC display options shared by `TocView` and `ReaderTocDrawerView` --
/// Legado's TOC-menu toggles `AppConfig.tocCountWords` (显示字数, on by default there too) and
/// `AppConfig.tocUiUseReplace` (标题使用替换规则, off by default).
enum TocDisplaySettings {
    static let showWordCountKey = "toc.showWordCount"
    static let useReplaceForTitleKey = "toc.useReplaceForTitle"
}
