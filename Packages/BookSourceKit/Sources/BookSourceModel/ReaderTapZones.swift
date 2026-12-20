import Foundation

/// What tapping one of the reader's 9 screen zones does -- matches Legado's own configurable
/// tap-zone actions (`ClickActionConfigDialog.kt`'s 14-entry `actions` map). Scroll mode and the 4
/// 翻页 styles each have their own grid (`standard` / `pagedStandard`): in scroll mode
/// `.nextPage`/`.previousPage` scroll by about a screen, in 翻页 modes they turn the page.
///
/// Deliberately omits 2 of Legado's 14: `sync_book_progress_t` (manual "sync reading progress" tap)
/// has nothing to bind to -- this app has no cloud/WebDAV sync feature at all, unlike Legado. And
/// `replace_state_change` (`ReadBook.book.useReplaceRule` toggle -- a per-book on/off switch,
/// persisted on the book itself) maps to `togglePurification` here but only *opens* the existing
/// 净化规则 panel rather than replicating the per-book bool: this app has no such field on its book
/// models yet, and adding one is a persistence-layer change in its own right, not a tap-zone wiring
/// task.
public enum ReaderTapZoneAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case none, toggleChrome, previousChapter, nextChapter, openToc, nextPage, previousPage, exitReader
    case readAloudPreviousParagraph, readAloudNextParagraph, toggleReadAloudPauseResume
    case toggleBookmark, editContent, togglePurification, contentSearch

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "无操作"
        case .toggleChrome: return "显示/隐藏菜单"
        case .previousChapter: return "上一章"
        case .nextChapter: return "下一章"
        case .openToc: return "打开目录"
        case .nextPage: return "下一页"
        case .previousPage: return "上一页"
        case .exitReader: return "退出阅读"
        case .readAloudPreviousParagraph: return "朗读上一段"
        case .readAloudNextParagraph: return "朗读下一段"
        case .toggleReadAloudPauseResume: return "朗读暂停/继续"
        case .toggleBookmark: return "添加/取消书签"
        case .editContent: return "编辑本章内容"
        case .togglePurification: return "净化规则"
        case .contentSearch: return "搜索本书内容"
        }
    }
}

/// A 3×3 grid of tap-zone actions, row-major (index 0 = top-left, 8 = bottom-right) -- mirrors
/// Legado's own `ClickActionConfigDialog` tap-region model (tl/tc/tr/ml/mc/mr/bl/bc/br), just with
/// a smaller action set (see `ReaderTapZoneAction`'s doc comment for why). Stored as a JSON string
/// via `@AppStorage` rather than 9 separate keys, since `@AppStorage` property wrappers can't be
/// declared dynamically in a loop.
public struct ReaderTapZoneGrid: Codable, Equatable, Sendable {
    public var actions: [ReaderTapZoneAction]

    public init(actions: [ReaderTapZoneAction]) {
        self.actions = actions
    }

    /// Scroll mode's default: middle column toggles the menu, side columns change chapter (what
    /// this reader has always done in scroll mode).
    public static let standard = ReaderTapZoneGrid(actions: [
        .toggleChrome, .toggleChrome, .toggleChrome,
        .previousChapter, .toggleChrome, .nextChapter,
        .previousChapter, .toggleChrome, .nextChapter
    ])

    /// 翻页 modes' default -- the fixed layout those modes always had (Legado's own default too):
    /// left column = previous page, right column = next page, middle = menu.
    public static let pagedStandard = ReaderTapZoneGrid(actions: [
        .previousPage, .toggleChrome, .nextPage,
        .previousPage, .toggleChrome, .nextPage,
        .previousPage, .toggleChrome, .nextPage
    ])

    /// Which of the 9 zones a point falls in -- rows and columns are equal thirds of the area,
    /// out-of-range points clamp to the nearest edge zone.
    public static func zone(x: Double, y: Double, width: Double, height: Double) -> (row: Int, col: Int) {
        guard width > 0, height > 0 else { return (1, 1) }
        let col = min(2, max(0, Int(x / (width / 3))))
        let row = min(2, max(0, Int(y / (height / 3))))
        return (row, col)
    }

    public func action(row: Int, col: Int) -> ReaderTapZoneAction {
        let index = row * 3 + col
        guard actions.indices.contains(index) else { return .toggleChrome }
        return actions[index]
    }

    public mutating func setAction(_ action: ReaderTapZoneAction, row: Int, col: Int) {
        let index = row * 3 + col
        guard actions.indices.contains(index) else { return }
        actions[index] = action
    }

    public func encoded() -> String {
        guard let data = try? JSONEncoder().encode(self), let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }

    public static let standardEncoded: String = standard.encoded()
    public static let pagedStandardEncoded: String = pagedStandard.encoded()

    /// The stored grid, or `fallback` when there's nothing valid stored.
    public static func decode(_ raw: String, fallback: ReaderTapZoneGrid = .standard) -> ReaderTapZoneGrid {
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ReaderTapZoneGrid.self, from: data),
              decoded.actions.count == 9 else {
            return fallback
        }
        return decoded
    }
}
