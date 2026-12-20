import Foundation

/// 书架布局: the classic list, or a cover grid with 3–6 columns (Legado's `bookshelfLayout`:
/// 列表 / 网格二…六列 -- two columns makes covers too big on a phone, so it starts at three).
public enum ShelfLayout: String, CaseIterable, Identifiable, Sendable {
    case list, grid3, grid4, grid5, grid6

    public var id: String { rawValue }

    /// Unknown stored values (from a newer/older version) fall back to the list.
    public init(stored: String) {
        self = ShelfLayout(rawValue: stored) ?? .list
    }

    public var isGrid: Bool { self != .list }

    /// Grid columns; 1 for the list.
    public var columns: Int {
        switch self {
        case .list: return 1
        case .grid3: return 3
        case .grid4: return 4
        case .grid5: return 5
        case .grid6: return 6
        }
    }

    public var displayName: String {
        isGrid ? "网格 \(columns) 列" : "列表"
    }

    /// The grid with this many columns (clamped to 3...6).
    public static func grid(columns: Int) -> ShelfLayout {
        switch min(max(columns, 3), 6) {
        case 3: return .grid3
        case 4: return .grid4
        case 5: return .grid5
        default: return .grid6
        }
    }
}
