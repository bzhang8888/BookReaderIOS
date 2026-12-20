import Foundation

/// What one corner of the reading page's 页眉 / 页脚 shows -- Legado's `dialog_tip_config`
/// (页眉 / 页脚 each with left / center / right slots).
public enum ReaderTipSlot: String, CaseIterable, Identifiable, Codable, Sendable {
    case none, chapterTitle, bookTitle, time, battery, timeAndBattery
    case pageInChapter, totalProgress, pageAndProgress, chapterProgress, fullProgress

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "不显示"
        case .chapterTitle: return "章节名"
        case .bookTitle: return "书名"
        case .time: return "时间"
        case .battery: return "电量"
        case .timeAndBattery: return "时间和电量"
        case .pageInChapter: return "本章页码"
        case .totalProgress: return "全书进度"
        case .pageAndProgress: return "页码和进度"
        case .chapterProgress: return "第几章"
        case .fullProgress: return "章 · 页 · 进度"
        }
    }

    /// Whether the slot needs the battery icon next to its text.
    public var showsBattery: Bool { self == .battery || self == .timeAndBattery }
}

/// The six slots plus whether each bar is shown. Default = the reference reader: 章节名 | 书名 on
/// top, 页码和进度 | 时间和电量 at the bottom.
public struct ReaderTipLayout: Codable, Equatable, Sendable {
    public var showHeader: Bool
    public var showFooter: Bool
    public var headerLeft: ReaderTipSlot
    public var headerCenter: ReaderTipSlot
    public var headerRight: ReaderTipSlot
    public var footerLeft: ReaderTipSlot
    public var footerCenter: ReaderTipSlot
    public var footerRight: ReaderTipSlot

    public init(
        showHeader: Bool = true, showFooter: Bool = true,
        headerLeft: ReaderTipSlot = .chapterTitle, headerCenter: ReaderTipSlot = .none, headerRight: ReaderTipSlot = .bookTitle,
        footerLeft: ReaderTipSlot = .pageAndProgress, footerCenter: ReaderTipSlot = .none, footerRight: ReaderTipSlot = .timeAndBattery
    ) {
        self.showHeader = showHeader
        self.showFooter = showFooter
        self.headerLeft = headerLeft
        self.headerCenter = headerCenter
        self.headerRight = headerRight
        self.footerLeft = footerLeft
        self.footerCenter = footerCenter
        self.footerRight = footerRight
    }

    public static let standard = ReaderTipLayout()

    public func encoded() -> String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    public static func decode(_ raw: String) -> ReaderTipLayout {
        guard let data = raw.data(using: .utf8), let layout = try? JSONDecoder().decode(ReaderTipLayout.self, from: data) else {
            return .standard
        }
        return layout
    }
}

/// Everything a tip slot can show, as of now.
public struct ReaderTipContext: Sendable {
    public var chapterTitle: String
    public var bookTitle: String
    /// 1-based page in the chapter and the chapter's page count (`nil` while unknown).
    public var page: Int?
    public var pageCount: Int?
    /// 1-based chapter number and the chapter count.
    public var chapterNumber: Int
    public var chapterCount: Int
    /// Whole-book progress, already formatted ("12.3%").
    public var progressText: String
    public var now: Date
    /// 0...1, `nil` when unknown (simulator, monitoring off).
    public var batteryLevel: Double?

    public init(
        chapterTitle: String, bookTitle: String, page: Int?, pageCount: Int?, chapterNumber: Int, chapterCount: Int,
        progressText: String, now: Date, batteryLevel: Double?
    ) {
        self.chapterTitle = chapterTitle
        self.bookTitle = bookTitle
        self.page = page
        self.pageCount = pageCount
        self.chapterNumber = chapterNumber
        self.chapterCount = chapterCount
        self.progressText = progressText
        self.now = now
        self.batteryLevel = batteryLevel
    }
}

public enum ReaderTipText {
    public static func text(_ slot: ReaderTipSlot, _ context: ReaderTipContext, calendar: Calendar = .current) -> String {
        let pageText = context.page.flatMap { page in context.pageCount.map { "\(page)/\($0)" } }
        switch slot {
        case .none: return ""
        case .chapterTitle: return context.chapterTitle
        case .bookTitle: return context.bookTitle
        case .time: return time(context.now, calendar: calendar)
        case .battery: return battery(context.batteryLevel)
        case .timeAndBattery:
            let level = battery(context.batteryLevel)
            return level.isEmpty ? time(context.now, calendar: calendar) : "\(time(context.now, calendar: calendar)) \(level)"
        case .pageInChapter: return pageText ?? ""
        case .totalProgress: return context.progressText
        case .pageAndProgress: return [pageText, context.progressText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        case .chapterProgress: return "第 \(context.chapterNumber)/\(context.chapterCount) 章"
        case .fullProgress:
            return ["第 \(context.chapterNumber)/\(context.chapterCount) 章", pageText.map { "第 \($0) 页" }, context.progressText]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    /// "20:51" -- 24-hour, always two-digit minutes.
    public static func time(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "65" (percent, the way the reference reader prints it next to the icon); "" when unknown.
    public static func battery(_ level: Double?) -> String {
        guard let level, level >= 0 else { return "" }
        return "\(Int((min(level, 1) * 100).rounded()))"
    }

    /// SF Symbol for the battery level: battery.0/25/50/75/100.
    public static func batterySymbol(_ level: Double?) -> String {
        guard let level, level >= 0 else { return "battery.100" }
        switch level {
        case ..<0.13: return "battery.0"
        case ..<0.38: return "battery.25"
        case ..<0.63: return "battery.50"
        case ..<0.88: return "battery.75"
        default: return "battery.100"
        }
    }
}

/// 字重 for the reading text (Legado's 字体粗细: 细 / 正常 / 粗, plus a 中粗 step).
public enum ReaderTextWeight: String, CaseIterable, Identifiable, Codable, Sendable {
    case light, regular, medium, bold

    public var id: String { rawValue }

    public init(stored: String?) {
        self = stored.flatMap(ReaderTextWeight.init(rawValue:)) ?? .regular
    }

    public var displayName: String {
        switch self {
        case .light: return "细"
        case .regular: return "常规"
        case .medium: return "中粗"
        case .bold: return "粗"
        }
    }
}

/// 字距 is stored in points and kept within what still reads well.
public enum ReaderLetterSpacing {
    public static let range: ClosedRange<Double> = 0...6

    public static func clamped(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
