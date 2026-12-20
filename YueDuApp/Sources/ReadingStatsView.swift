import SwiftUI
import UIKit
import Persistence

/// One open book's 阅读时长 bookkeeping (a `ReadingTimeTracker`), saved to `ReadingTimeStore` now
/// and then. A plain class on purpose: activity is reported on every page turn and scroll step, and
/// nothing should redraw for it.
final class ReadingTimeSession {
    private var tracker = ReadingTimeTracker()

    func activity() {
        tracker.activity(at: Date())
    }

    /// Saves the time counted so far; `pause` also stops the clock until the next activity (reader
    /// closed, app left the foreground).
    func save(to store: ReadingTimeStore, bookName: String, author: String, pause: Bool = false) {
        let now = Date()
        if pause { tracker.pause(at: now) }
        let seconds = tracker.take(at: now)
        guard seconds >= 1 else { return }
        Task { try? await store.add(seconds: seconds, bookName: bookName, author: author, at: now) }
    }
}

/// 阅读统计: reading time today / in total / streak / days read, the last 7 days as bars, a month
/// calendar coloured by minutes read (tap a day for its books), time per book, and the shelf
/// numbers that used to be all this page had.
struct ReadingStatsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var entries: [ReadingTimeEntry] = []
    @State private var shelfBooks: [ShelfBook] = []
    @State private var localBooks: [LocalBook] = []
    @State private var isLoading = true
    @State private var month = ReadingStatsView.monthStart(of: Date())
    @State private var selectedDay = ReadingTimeStats.dayKey(Date())
    @State private var showsAllBooks = false
    @State private var isConfirmingClear = false

    private var calendar: Calendar { .current }
    private var todayKey: String { ReadingTimeStats.dayKey(Date()) }

    // MARK: Shelf numbers

    /// Local books also have a `local://` shelf entry (see `LocalShelfSync`); counted once.
    private var onlineShelfBooks: [ShelfBook] { shelfBooks.filter { !$0.isLocal } }
    private var totalBooks: Int { onlineShelfBooks.count + localBooks.count }

    private var startedBooks: Int {
        onlineShelfBooks.filter { $0.lastReadAt != nil }.count + localBooks.filter { $0.lastReadAt != nil }.count
    }

    /// Rough "how long have you been using this" number -- days since the earliest `addedAt`
    /// across every book, shelf or local.
    private var daysSinceFirstBook: Int? {
        let dates = onlineShelfBooks.map(\.addedAt) + localBooks.map(\.addedAt)
        guard let earliest = dates.min() else { return nil }
        let days = calendar.dateComponents([.day], from: earliest, to: Date()).day ?? 0
        return max(0, days)
    }

    private var recentlyRead: [RecentEntry] {
        let shelfEntries = onlineShelfBooks.compactMap { book -> RecentEntry? in
            guard let lastReadAt = book.lastReadAt else { return nil }
            return RecentEntry(id: "shelf-\(book.bookUrl)", name: book.name, chapterTitle: book.lastReadChapterTitle, lastReadAt: lastReadAt)
        }
        let localEntries = localBooks.compactMap { book -> RecentEntry? in
            guard let lastReadAt = book.lastReadAt else { return nil }
            let chapterTitle = book.lastReadChapterIndex.flatMap { book.chapters.indices.contains($0) ? book.chapters[$0].title : nil }
            return RecentEntry(id: "local-\(book.id)", name: book.title, chapterTitle: chapterTitle, lastReadAt: lastReadAt)
        }
        return Array((shelfEntries + localEntries).sorted { $0.lastReadAt > $1.lastReadAt }.prefix(5))
    }

    // MARK: Reading time

    private var dayTotals: [String: Double] { ReadingTimeStats.byDay(entries) }
    private var bookTotals: [ReadingTimeBookTotal] { ReadingTimeStats.byBook(entries) }

    var body: some View {
        List {
            Section {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
                    statTile(label: "今日阅读", value: ReadingTimeStats.compact(dayTotals[todayKey] ?? 0))
                    statTile(label: "累计阅读", value: ReadingTimeStats.compact(ReadingTimeStats.total(entries)))
                    statTile(label: "连续阅读", value: "\(ReadingTimeStats.streak(entries, today: Date())) 天")
                    statTile(label: "阅读天数", value: "\(ReadingTimeStats.readingDays(entries)) 天")
                }
                .padding(.vertical, 6)
            } footer: {
                Text("翻页、滚动、点按和听书时计时；停在一页超过 5 分钟后不再计入，退到后台也不计。")
            }

            Section("近 7 天 · 分钟") {
                ReadingWeekBars(days: ReadingTimeStats.recentDays(7, today: Date(), entries), selectedDay: selectedDay) { day in
                    selectedDay = day.day
                    month = Self.monthStart(of: day.date)
                }
                .padding(.vertical, 6)
            }

            Section("阅读日历") {
                monthHeader
                calendarGrid
                heatLegend
                dayDetail
            }

            bookSection

            if !recentlyRead.isEmpty {
                Section("最近阅读") {
                    ForEach(recentlyRead) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).font(.subheadline)
                            if let chapterTitle = entry.chapterTitle, !chapterTitle.isEmpty {
                                Text(chapterTitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section("书架") {
                LabeledContent("书籍总数", value: "\(totalBooks)")
                LabeledContent("已开始阅读", value: "\(startedBooks)")
                if let days = daysSinceFirstBook {
                    LabeledContent("使用天数", value: "\(days)")
                }
            }

            if !entries.isEmpty {
                Section {
                    Button("清除阅读时长记录", role: .destructive) { isConfirmingClear = true }
                }
            }
        }
        .overlay {
            if isLoading { ProgressView() }
        }
        .confirmationDialog("清除所有阅读时长记录？", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                Task {
                    try? await env.readingTimeStore.removeAll()
                    await load()
                }
            }
        } message: {
            Text("书架和阅读进度不受影响。")
        }
        .navigationTitle("阅读统计")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    // MARK: Pieces

    private func statTile(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var monthHeader: some View {
        let parts = calendar.dateComponents([.year, .month], from: month)
        let isCurrentMonth = Self.monthStart(of: Date()) == month
        return HStack {
            Button {
                shiftMonth(-1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel("上个月")
            Spacer()
            Text("\(String(parts.year ?? 0))年\(parts.month ?? 0)月")
                .font(.headline)
            Spacer()
            Button {
                shiftMonth(1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(isCurrentMonth)
            .accessibilityLabel("下个月")
        }
        .buttonStyle(.borderless)
    }

    private var calendarGrid: some View {
        let parts = calendar.dateComponents([.year, .month], from: month)
        let grid = ReadingTimeStats.monthGrid(year: parts.year ?? 2000, month: parts.month ?? 1, calendar: calendar)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
        let totals = dayTotals
        let today = todayKey
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(Array(weekdayHeaders.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(grid.enumerated()), id: \.offset) { _, day in
                if let day {
                    dayCell(day, seconds: totals[day] ?? 0, isToday: day == today, isFuture: day > today)
                } else {
                    Color.clear
                        .aspectRatio(1, contentMode: .fit)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func dayCell(_ day: String, seconds: Double, isToday: Bool, isFuture: Bool) -> some View {
        let level = ReadingTimeStats.heatLevel(seconds)
        let isSelected = day == selectedDay
        return RoundedRectangle(cornerRadius: 4)
            .fill(level == 0 ? ReadingStatsPalette.empty : ReadingStatsPalette.heat[level - 1])
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                Text(String(Int(day.suffix(2)) ?? 0))
                    .font(.caption2.weight(isToday ? .bold : .regular))
                    .foregroundStyle(ReadingStatsPalette.dayInk(level: level))
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.primary, lineWidth: 1.5)
                        .padding(-2.5)
                }
            }
            .opacity(isFuture ? 0.35 : 1)
            .contentShape(Rectangle())
            .onTapGesture {
                if !isFuture { selectedDay = day }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.dayTitle(day) + "，" + (seconds >= 60 ? ReadingTimeStats.format(seconds) : "没有阅读"))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    /// The colour scale, so the calendar never relies on telling shades apart unaided.
    private var heatLegend: some View {
        let steps: [(level: Int, label: String)] = [(0, "未读"), (1, "<15"), (2, "15–30"), (3, "30–60"), (4, "≥60")]
        return HStack(spacing: 10) {
            ForEach(steps, id: \.level) { step in
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(step.level == 0 ? ReadingStatsPalette.empty : ReadingStatsPalette.heat[step.level - 1])
                        .frame(width: 10, height: 10)
                    Text(step.label)
                }
            }
            Text("分钟")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("颜色越深读得越久：最浅不到 15 分钟，最深 1 小时以上")
    }

    @ViewBuilder
    private var dayDetail: some View {
        let books = ReadingTimeStats.books(on: selectedDay, entries)
        let total = ReadingTimeStats.total(books)
        HStack {
            Text(Self.dayTitle(selectedDay) + (selectedDay == todayKey ? "（今天）" : ""))
                .font(.subheadline.weight(.semibold))
            Spacer()
            Text(total >= 60 ? ReadingTimeStats.format(total) : "没有阅读")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        ForEach(books) { entry in
            HStack {
                Text(entry.bookName)
                    .font(.subheadline)
                    .lineLimit(1)
                Spacer()
                Text(ReadingTimeStats.format(entry.seconds))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var bookSection: some View {
        let books = bookTotals
        let longest = books.first?.seconds ?? 0
        Section("按书") {
            if books.isEmpty {
                Text("还没有阅读时长记录，打开一本书读一会儿就有了")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(showsAllBooks ? books : Array(books.prefix(10))) { book in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.bookName)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(bookSubtitle(book))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(ReadingTimeStats.format(book.seconds))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    // Ranked against the most-read book, on one shared baseline.
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(ReadingStatsPalette.track)
                            Capsule()
                                .fill(ReadingStatsPalette.bar)
                                .frame(width: longest > 0 ? max(geo.size.width * book.seconds / longest, 4) : 0)
                        }
                    }
                    .frame(height: 4)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
            }
            if books.count > 10 {
                Button(showsAllBooks ? "收起" : "显示全部 \(books.count) 本") { showsAllBooks.toggle() }
            }
        }
    }

    private func bookSubtitle(_ book: ReadingTimeBookTotal) -> String {
        var parts: [String] = []
        if !book.author.isEmpty { parts.append(book.author) }
        parts.append("共 \(book.days) 天")
        parts.append("最近 " + Self.dayTitle(book.lastDay))
        return parts.joined(separator: " · ")
    }

    /// 日 / 一 / … in the order the calendar's weeks start.
    private var weekdayHeaders: [String] {
        let symbols = ["日", "一", "二", "三", "四", "五", "六"]
        let first = calendar.firstWeekday - 1
        return (0..<7).map { symbols[(first + $0) % 7] }
    }

    private func shiftMonth(_ delta: Int) {
        guard let moved = calendar.date(byAdding: .month, value: delta, to: month) else { return }
        month = Self.monthStart(of: moved)
    }

    private static func monthStart(of date: Date) -> Date {
        let calendar = Calendar.current
        return calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    /// "2026-12-20" → "12月20日".
    private static func dayTitle(_ key: String) -> String {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return key }
        return "\(parts[1])月\(parts[2])日"
    }

    private func load() async {
        entries = (try? await env.readingTimeStore.all()) ?? []
        shelfBooks = (try? await env.shelfStore.all()) ?? []
        localBooks = (try? await env.localBookStore.all()) ?? []
        isLoading = false
    }
}

/// 近 7 天: one bar per day (minutes read) in the single series colour, at most 18pt wide with 4pt
/// rounded tops and square at the baseline, hairline gridlines at 0 / half / top with their minute
/// values, and only the longest day labelled. Tapping a day picks it in the calendar.
private struct ReadingWeekBars: View {
    let days: [ReadingTimeDay]
    let selectedDay: String
    let onSelect: (ReadingTimeDay) -> Void

    private let plotHeight: CGFloat = 110
    /// Room above the bars for the one value label.
    private let labelSpace: CGFloat = 16
    private let axisWidth: CGFloat = 30

    var body: some View {
        let top = ReadingTimeStats.axisMaximum(minutes: (days.map(\.seconds).max() ?? 0) / 60)
        let longest = days.filter { $0.seconds >= 60 }.max { $0.seconds < $1.seconds }?.day
        HStack(alignment: .top, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                ForEach([1.0, 0.5, 0.0], id: \.self) { fraction in
                    Text(String(Int(top * fraction)))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .alignmentGuide(.top) { d in
                            d[VerticalAlignment.center] - (labelSpace + plotHeight * (1 - fraction))
                        }
                }
            }
            .frame(width: axisWidth, height: labelSpace + plotHeight, alignment: .topTrailing)
            .accessibilityHidden(true)

            HStack(spacing: 0) {
                ForEach(days) { day in
                    column(day, top: top, isLongest: day.day == longest)
                }
            }
            .background(alignment: .top) { gridlines }
        }
    }

    private var gridlines: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: labelSpace)
            Rectangle().fill(ReadingStatsPalette.grid).frame(height: 1)
            Spacer(minLength: 0)
            Rectangle().fill(ReadingStatsPalette.grid).frame(height: 1)
            Spacer(minLength: 0)
            Rectangle().fill(ReadingStatsPalette.baseline).frame(height: 1)
        }
        .frame(height: labelSpace + plotHeight)
        .accessibilityHidden(true)
    }

    private func column(_ day: ReadingTimeDay, top: Double, isLongest: Bool) -> some View {
        let minutes = day.seconds / 60
        let height = top > 0 ? plotHeight * CGFloat(min(minutes / top, 1)) : 0
        let isToday = day.id == days.last?.id
        return VStack(spacing: 6) {
            VStack(spacing: 2) {
                if isLongest {
                    Text(String(Int(minutes)))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                    .fill(ReadingStatsPalette.bar)
                    .frame(width: 18, height: height)
            }
            .frame(maxWidth: .infinity)
            .frame(height: labelSpace + plotHeight, alignment: .bottom)
            Text(isToday ? "今天" : Self.weekday(day.date))
                .font(.caption2.weight(day.day == selectedDay ? .bold : .regular))
                .foregroundStyle(day.day == selectedDay ? .primary : .secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect(day) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((isToday ? "今天" : Self.weekday(day.date)) + "，" + (day.seconds >= 60 ? ReadingTimeStats.format(day.seconds) : "没有阅读"))
        .accessibilityAddTraits(.isButton)
    }

    private static func weekday(_ date: Date) -> String {
        let symbols = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return symbols[(Calendar.current.component(.weekday, from: date) - 1 + 7) % 7]
    }
}

/// 阅读统计 colours, from the data-viz reference palette: the series blue for bars; one blue ramp
/// for the calendar -- light to dark in light mode, flipped in dark mode so little reading recedes
/// into the background and a lot stands out; neutral hairlines.
private enum ReadingStatsPalette {
    static let bar = adaptive(light: 0x257DE0, dark: 0x338CED)
    static let track = adaptive(light: 0xCCE3FD, dark: 0x0E3D7E)
    static let empty = adaptive(light: 0xE7E7E7, dark: 0x303030)
    static let grid = adaptive(light: 0xE7E7E7, dark: 0x303030)
    static let baseline = adaptive(light: 0xC2C2C2, dark: 0x474747)
    /// Calendar levels 1...4 (`ReadingTimeStats.heatLevel`).
    static let heat: [Color] = [
        adaptive(light: 0xB6D5F8, dark: 0x0F4A96),
        adaptive(light: 0x6AABF1, dark: 0x2370CD),
        adaptive(light: 0x257DE0, dark: 0x519CED),
        adaptive(light: 0x0F4A96, dark: 0xB6D5F8),
    ]

    /// A day number on its cell: near-black on the light fills, white on the dark ones.
    static func dayInk(level: Int) -> Color {
        switch level {
        case 0: return .primary
        case 1, 2: return adaptive(light: 0x0B0B0B, dark: 0xFFFFFF)
        default: return adaptive(light: 0xFFFFFF, dark: 0x0B0B0B)
        }
    }

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1
            )
        })
    }
}

private struct RecentEntry: Identifiable {
    let id: String
    let name: String
    let chapterTitle: String?
    let lastReadAt: Date
}
