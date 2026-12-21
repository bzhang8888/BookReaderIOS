import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import BookSourceModel
import WebBookOrchestrator
import Persistence
import RuleEngine

/// Fully fetched-and-purified adjacent-chapter content, ready to display immediately (see
/// `ReaderView.prevChapterPreview`/`nextChapterPreview`'s doc comments) or promote straight to
/// "current" with no further network/purification work needed. `pageLayout` is filled in once
/// pagination (which needs the measured screen size) has actually run against `text` -- may briefly
/// be `nil` right after the text itself arrives, and is recomputed by `repaginateForScroll` whenever
/// reading settings that affect page breaks change, exactly like the current chapter's own
/// `pageLayout`. Used for both the previous and the next chapter -- confirmed against Legado_Max's
/// `ReadBook` (`prevTextChapter`/`curTextChapter`/`nextTextChapter`) that its scroll mode keeps
/// exactly this same 3-chapter window resident, not just "current + next."
private struct AdjacentChapterPreview {
    let index: Int
    let title: String
    let text: String
    let matchedRules: [ReplaceRule]
    var pageLayout: ChapterPageLayout?
}

struct ReaderView: View {
    // These start as constructor params but can change in place when the user switches source
    // mid-read (see `switchSource`) -- kept as @State rather than the `let`s this started as so the
    // reader itself can adopt a new source/book/chapter-list without popping back and re-pushing a
    // whole new ReaderView (which would need a shared NavigationPath this view doesn't have access
    // to, given how deeply it's already nested under Shelf/Toc navigation).
    @State private var source: BookSource
    @State private var bookUrl: String
    @State private var tocUrl: String
    @State private var chapters: [BookChapter]
    @State private var bookTitle: String
    // Real bug found comparing against Legado: this reader never tracked the book's author at all,
    // so both its own 换源/章节换源 sheets hardcoded `bookAuthor: nil` into `ChangeSourceView` --
    // weakening its same-book filter to name-only matching only for these two in-reader entry
    // points (BookDetailView/ShelfView's own change-source flows already passed a real author).
    @State private var bookAuthor: String?
    @State private var currentIndex: Int

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Set instead of `errorMessage` when the chapter is behind a Cloudflare challenge.
    @State private var verificationRequest: HumanVerificationRequest?
    @State private var isShowingStyleSheet = false
    @State private var isShowingMoreSettings = false
    @State private var isSettingsPanelVisible = false
    @State private var isShowingTapZoneConfig = false
    @State private var isShowingChangeSource = false
    @State private var isShowingChapterSourceSwitch = false
    /// Non-nil once `switchChapterSource` has auto-matched a candidate chapter and fetched the
    /// alternate source's real TOC -- drives `ChapterSourcePickerView` via `.sheet(item:)`. See that
    /// context type's own doc comment.
    @State private var chapterSourcePicker: ChapterSourcePickerContext?
    @State private var isShowingToc = false
    /// Cover/intro for the book-info page shown above chapter 1 in scroll mode.
    @State private var bookInfoForCover: BookInfo?
    /// Set when opened through the shelf's 听书: read-aloud starts as soon as the first chapter
    /// has loaded, from the saved position.
    @State private var pendingAutoReadAloud = false
    @State private var isShowingPagedBookInfo = false
    /// Chapter titles as shown (作用于标题 purification rules applied), aligned with `chapters`;
    /// empty when no title rule applies. Stored titles stay untouched.
    @State private var displayTitles: [String] = []
    @AppStorage(ReaderSettingsKey.promptAddToShelfOnExit) private var promptAddToShelfOnExit = true
    /// Whether this book is on the shelf -- reading progress is only saved for shelved books, so
    /// leaving an unshelved one asks first (`requestExit`).
    @State private var isBookInShelf = true
    @State private var isShowingAddToShelfPrompt = false
    @State private var pagedFirstParagraphIndex = 0
    @State private var isShowingChapterWebPage = false
    /// 选择文字: the chapter shown in a selectable text view, and what was picked there -- run once
    /// that sheet has closed.
    @State private var textSelection: TextSelectionContext?
    @State private var pendingSelectionAction: (SelectableTextSheet.Action, String, NSRange, Int?)?
    @State private var isShowingBookDetail = false
    @State private var cacheProgressText: String?
    @State private var cacheTask: Task<Void, Never>?
    @State private var readerToast: String?
    @State private var isShowingContentSearch = false
    @State private var isShowingAISummary = false
    @State private var isShowingDictLookup = false
    /// 正文插图 opened full screen, and where the page's pictures are on screen (taps are handled
    /// centrally, so they're matched against these frames -- see `ChapterImageHitRegistry`).
    @State private var viewedImage: ViewedChapterImage?
    /// 阅读时长: told about page turns, taps and read-aloud progress, saved every minute and when
    /// the reader closes or the app leaves the foreground.
    @State private var readingTime = ReadingTimeSession()
    /// This book's 划线 / 笔记 (drawn on the page, listed in the 目录 drawer's 标注 tab), and the one
    /// being edited.
    @State private var annotations: [TextAnnotation] = []
    @State private var editingAnnotation: TextAnnotation?
    /// WebDAV 同步阅读进度: checked once after the first chapter loads; the last position uploaded.
    @State private var hasPulledCloudProgress = false
    @State private var lastUploadedProgress = ""
    @State private var imageHits = ChapterImageHitRegistry()
    @State private var isShowingContentEdit = false
    @State private var isShowingWebSearch = false
    @State private var isShowingReplaceRules = false
    // Drive the reader's custom long-press-paragraph menu (`pageBlock`'s `.contextMenu`, `.scroll`
    // mode only -- see that modifier's doc comment for why paginated mode isn't included). One
    // shared holder for "which paragraph's text is this action about" rather than a separate copy
    // per action, since only one of dict/web-search/content-search/purify-seed is ever open at once.
    @State private var paragraphMenuText = ""
    @State private var isShowingReplaceRuleSeed = false
    @State private var isShowingParagraphShareSheet = false
    @State private var isChromeVisible = true
    // Brightness is a toggleable quick-access row (tap the "亮度" icon to reveal/hide it), not a
    // permanently-visible slider -- matches the reference reading app the user pointed at directly
    // (a slider taking up a full row at all times, whether or not anyone's about to touch it, was
    // part of what made the previous chrome feel cluttered).
    @State private var isBrightnessVisible = false
    @State private var isCurrentChapterBookmarked = false
    @State private var matchedReplaceRules: [ReplaceRule] = []
    @State private var screenBrightness: Double = Double(UIScreen.main.brightness)
    @State private var highlightRules: [HighlightRule] = []
    @State private var isAutoScrolling = false
    @State private var autoScrollTask: Task<Void, Never>?
    @StateObject private var readAloud = ReadAloudController()
    @StateObject private var httpReadAloud = HttpReadAloudController()
    @State private var httpTTSEngines: [HttpTTSEngine] = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(ReaderSettingsKey.fontSize) private var fontSize: Double = 18
    @AppStorage(ReaderSettingsKey.fontName) private var fontName: String = ""
    @AppStorage(ReaderSettingsKey.backgroundImageStamp) private var backgroundImageStamp: Double = 0
    /// Bumped once a downloadable font has been activated, so pagination re-measures with it.
    @State private var fontActivation = 0
    @State private var fontDownloadProgress: Double?
    @State private var backgroundPickerItem: PhotosPickerItem?
    @State private var isImportingFont = false
    @State private var customFontFamilies: [String] = []
    @AppStorage(ReaderSettingsKey.lineSpacing) private var lineSpacing: Double = 8
    @AppStorage(ReaderSettingsKey.paragraphSpacing) private var paragraphSpacing: Double = 8
    @AppStorage(ReaderSettingsKey.theme) private var theme: ReaderTheme = .day
    @AppStorage(ReaderSettingsKey.keepScreenOn) private var keepScreenOn: Bool = true
    @AppStorage(ReaderSettingsKey.readAloudRate) private var readAloudRate: Double = 0.5
    @AppStorage(ReaderSettingsKey.chineseConversion) private var chineseConversion: ChineseConversionMode = .off
    @AppStorage(ReaderSettingsKey.autoScrollInterval) private var autoScrollInterval: Double = 3.0
    @AppStorage(ReaderSettingsKey.tapZoneGrid) private var tapZoneGridRaw: String = ReaderTapZoneGrid.standardEncoded
    @AppStorage(ReaderSettingsKey.tapZoneGridPaged) private var pagedTapZoneGridRaw: String = ReaderTapZoneGrid.pagedStandardEncoded
    @AppStorage(ReaderSettingsKey.tipLayout) private var tipLayoutRaw = ReaderTipLayout.standard.encoded()
    // 字距 / 字重 / 两端对齐 (read here so a change re-renders and re-paginates).
    @AppStorage(ReaderSettingsKey.letterSpacing) private var letterSpacing: Double = 0
    @AppStorage(ReaderSettingsKey.fontWeight) private var fontWeightRaw = ReaderTextWeight.regular.rawValue
    @AppStorage(ReaderSettingsKey.justifyText) private var justifyText = true
    private var tipLayout: ReaderTipLayout { ReaderTipLayout.decode(tipLayoutRaw) }
    @AppStorage(ReaderSettingsKey.volumeKeyPage) private var volumeKeyPageEnabled: Bool = false
    @State private var volumeButtonController = VolumeButtonPageTurnController()
    @AppStorage(ReaderSettingsKey.eyeCareEnabled) private var eyeCareEnabled: Bool = false
    @AppStorage(ReaderSettingsKey.eyeCareIntensity) private var eyeCareIntensity: Double = 0.35
    @AppStorage(ReaderSettingsKey.eyeCareScheduleEnabled) private var eyeCareScheduleEnabled: Bool = false
    @AppStorage(ReaderSettingsKey.eyeCareScheduleStartHour) private var eyeCareScheduleStartHour: Int = 20
    @AppStorage(ReaderSettingsKey.eyeCareScheduleEndHour) private var eyeCareScheduleEndHour: Int = 6
    @AppStorage(ReaderSettingsKey.touchSlop) private var touchSlop: Double = 50
    @AppStorage(ReaderSettingsKey.selectedHttpTTSEngineID) private var selectedHttpTTSEngineID: String = ""
    @AppStorage(ReaderSettingsKey.customThemeBackgroundHex) private var customThemeBackgroundHex: String = "#FFFFFF"
    @AppStorage(ReaderSettingsKey.customThemeTextHex) private var customThemeTextHex: String = "#0D0D0D"
    @AppStorage(ReaderSettingsKey.pageTurnStyle) private var pageTurnStyle: PageTurnStyle = .scroll
    @AppStorage(ReaderSettingsKey.prefetchChapterCount) private var prefetchChapterCount: Int = 1
    @AppStorage(ReaderSettingsKey.backwardPrefetchChapterCount) private var backwardPrefetchChapterCount: Int = 1
    @AppStorage(ReaderSettingsKey.screenOrientationLock) private var screenOrientationLock: ReaderOrientationLock = .followSystem
    @AppStorage(ReaderSettingsKey.progressBarBehavior) private var progressBarBehavior: ProgressBarBehavior = .page
    // Shared between `prefetchUpcomingChapters`/`prefetchPreviousChapters` so together they never
    // have more than 2 chapter fetches in flight -- see `PrefetchLimiter`'s doc comment. `@State`
    // (not a plain `let`) because a SwiftUI View struct's stored properties are recreated on every
    // body re-evaluation; only `@State`'s underlying storage survives across those, which this needs
    // to stay one actor instance for the life of the reading session, not a fresh one per re-render.
    @State private var prefetchLimiter = PrefetchLimiter(limit: 2)
    // Only ever set to `.last` right before `goTo` steps backward across a paginated chapter's
    // boundary (see `goTo`'s doc comment) -- every other navigation path defaults back to `.first`.
    @State private var pageAnchor: PageAnchor = .first
    @State private var pageTurnRequest: PageTurnRequest?
    @State private var pageJumpRequest: Int?
    @State private var pagedPageProgress: (current: Int, total: Int)?
    // Local override while the user is actively dragging the progress seekbar -- lets the slider
    // show the finger's live position instead of snapping back to the real page on every tiny
    // movement; cleared (reverting to tracking `pagedPageProgress` again) once the drag ends and
    // `pageJumpRequest` has been sent.
    @State private var pageSeekDragValue: Double?
    // Same idea as `pageSeekDragValue`, for `.chapter` progress-bar mode's seekbar.
    @State private var chapterSeekDragValue: Double?
    // `ReadMenu.kt`'s `confirmSkipToChapter` -- Legado only asks "确定要跳转章节吗？" once per reading
    // session (this reader instance's lifetime), not on every single chapter-jump drag.
    @State private var hasConfirmedChapterJumpThisSession = false
    @State private var pendingChapterJumpIndex: Int?
    @State private var isAutoPaging = false
    @State private var autoPageTask: Task<Void, Never>?
    // Re-evaluated every minute so a schedule-only filter actually turns on/off while the reader
    // stays open across the boundary, not just whenever the view happens to redraw for other reasons.
    @State private var scheduleTick = Date()
    private let scheduleTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    /// Set from `init`'s `resumeCharacterOffset` when opening a book that was left mid-chapter;
    /// consumed (scrolled-to, then cleared) the first time `repaginateForScroll` runs against this
    /// chapter's real (non-empty) text -- converting a saved character offset into a scroll target
    /// needs the actual page layout, which only exists once pagination has run. Only meaningful in
    /// `.scroll` mode -- see `currentPageIndexInChapter`'s doc comment for why paginated mode doesn't
    /// track this.
    @State private var pendingResumeCharacterOffset: Int?
    /// Which page of the current chapter is showing in `.scroll` mode -- the single authoritative
    /// reading-position variable, advanced exactly once per full page crossing by `stepToNextPage`/
    /// `stepToPreviousPage` (never guessed at after the fact). *Persisted* to `ShelfStore`
    /// periodically (`scheduleTimer`) and on `.onDisappear`/backgrounding (see those handlers), not
    /// on every drag frame, since writing to disk that often would be wasteful. Scoped to `.scroll`
    /// mode only -- `PagedChapterReaderView` already tracks its own page position independently for
    /// the 4 paginated styles.
    @State private var currentPageIndexInChapter = 0
    /// Live pixel offset of the *current* page from its resting position in `.scroll` mode --
    /// positive means dragged down (revealing the previous page/chapter above), negative means
    /// dragged up (revealing the next page/chapter below). Exactly mirrors Legado_Max's real
    /// `ContentTextView.pageOffset`: driven directly by raw touch deltas rather than a native
    /// `ScrollView`, and only ever adjusted (by exactly one page's height) at the instant a page or
    /// chapter boundary is actually crossed (`commitPageOffset`) -- never snapped back to 0 just
    /// because a drag ended, so it can rest at any sub-page position exactly like a real continuous
    /// scroll. This reader's previous `.scroll` mode was built on a native `ScrollView` plus
    /// SwiftUI preference-key position *detection* instead -- real-device testing repeatedly found
    /// that "detect after the fact and correct" approach racy (chapters failing to connect,
    /// backward-cascade jumps that got progressively harder to fully close off) in a way this
    /// direct, deterministic port of Legado's own mechanism doesn't have room for: there's no
    /// separate detection step to race against, the crossing *is* the state update.
    @State private var scrollOffsetState = ScrollOffsetState()
    /// Reads/writes go through `scrollOffsetState` (see `ScrollOffsetState` for why it isn't plain
    /// `@State`). Only `ScrollPageStack` reads it during rendering; every other use is in gesture
    /// callbacks and helpers, which don't make `ReaderView.body` depend on it.
    private var dragOffset: CGFloat {
        get { scrollOffsetState.offset }
        nonmutating set { scrollOffsetState.offset = newValue }
    }
    /// Drives the inertial fling after a released drag (see `startFling`).
    @State private var flingDriver = DisplayLinkDriver()
    /// `dragOffset`'s value at the moment the current drag gesture began, so each subsequent
    /// `.onChanged` call (whose own `value.translation` is always relative to *that* gesture's own
    /// start, resetting to zero every time a new touch begins) can be added on top of wherever
    /// `dragOffset` already was resting, instead of overwriting it.
    @State private var dragGestureBaseOffset: CGFloat = 0
    /// Set while an *animated* page turn (volume key, tap zone, auto-scroll) is sliding into place
    /// -- mirrors `PagedChapterReaderView.pendingTransitionTask`'s exact purpose: the visual slide
    /// runs under `withAnimation` immediately, but the actual page-index commit (and the chance to
    /// cross a chapter boundary) is deliberately deferred until the animation would have visually
    /// finished, matching Legado's own `PageDelegate.nextPageByAnim`/`startScroll` (animate first,
    /// commit once the scroll settles) as distinct from a live finger-drag's immediate, un-animated
    /// `commitPageOffset` calls.
    @State private var pendingPageStepTask: Task<Void, Never>?
    /// Real, screen-measured pagination of the *current* chapter's `text` -- confirmed against
    /// Legado_Max's real source that `.scroll` mode there is built on the same page-splitting engine
    /// as its non-scroll paginated modes (not a raw continuous-text flow), which is what real usage
    /// feedback asked this reader to match (down to the bottom-left "page N/M in this chapter"
    /// indicator a real screenshot showed). Reuses `ChapterPaginator`/`ChapterPageLayout`, the exact
    /// same already-shipped, already-tested machinery `PagedChapterReaderView` uses for its own 4
    /// paginated styles -- not a second, separately-risked pagination implementation.
    @State private var pageLayout: ChapterPageLayout?
    /// Just the *text* pagination last ran against (not the fuller key `.task(id:)` uses, which also
    /// includes font/spacing/size) -- lets `repaginateForScroll` tell "the chapter changed" (reset
    /// `currentPageIndexInChapter` to 0) apart from "only a reading-settings slider changed, same
    /// chapter" (try to stay on roughly the same page instead of jumping back to page 1 every time).
    /// Mirrors `PagedChapterReaderView.lastPaginatedText` exactly, including comparing on text alone.
    @State private var lastPaginatedScrollText: String?
    /// The measured on-screen content area (screen size minus this reader's page margins) --
    /// `ChapterPaginator` needs this to know how much text fits one "page." Stored as `@State`
    /// (rather than only known inside the `GeometryReader` closure) because `loadNextChapterPreview`
    /// needs it too, from outside `body`.
    @State private var scrollPageSize: CGSize = .zero
    /// The next chapter's content, already fetched *and* purified (replace rules + Chinese
    /// conversion already applied, exactly like `text` itself), appended visually below the current
    /// chapter's own paragraphs -- see the rendering code in `scrollModeBody` and
    /// `commitToNextChapterPreview` for the full picture. Real usage feedback pointed at a reference
    /// app (screenshot: chapter 3's ending, a gap, then chapter 4's title as a heading, then chapter
    /// 4's own text -- all in one continuous scroll) where chapters visually flow into each other
    /// instead of this reader's previous behavior (hit the bottom -> the whole screen reloads to a
    /// blank top).
    @State private var nextChapterPreview: AdjacentChapterPreview?
    /// Same idea as `nextChapterPreview`, mirrored backward -- the previous chapter's content,
    /// prepended above the current chapter's own heading, so scrolling *up* past the top connects
    /// into the previous chapter exactly the same way scrolling down connects into the next one.
    /// Real usage feedback: this reader only ever kept "current + next" resident, requiring an
    /// explicit "下一章" tap to see anything beyond the one chapter ahead and never letting you
    /// scroll backward at all -- confirmed against Legado_Max's `ReadBook` that it keeps a symmetric
    /// 3-chapter window (`prevTextChapter`/`curTextChapter`/`nextTextChapter`) resident at all times,
    /// not just one chapter ahead. See `commitToPrevChapterPreview` for how crossing into this
    /// chapter promotes it to current (a pure pointer-shuffle, no refetch -- the chapter that was
    /// "current" a moment ago becomes the new `nextChapterPreview` for free, exactly mirroring
    /// `ReadBook.moveToPrevChapter`'s `nextTextChapter = curTextChapter; curTextChapter = prevTextChapter`).
    @State private var prevChapterPreview: AdjacentChapterPreview?
    /// Set right before a seamless preview-commit changes `currentIndex` -- consumed by `load()` (see
    /// its own doc comment) so `.task(id:)` firing from that same `currentIndex` change doesn't
    /// redundantly re-fetch content that's already sitting on screen, which would also flash the
    /// loading spinner over it.
    @State private var justCommittedFromPreview = false
    /// Same idea as `justCommittedFromPreview` but consumed by `.onChange(of: currentIndex)` instead
    /// of `load()` -- kept as its own separate flag rather than reusing `justCommittedFromPreview`
    /// because there's no guaranteed ordering between `.task(id:)` (which resets that one, inside
    /// `load()`) and `.onChange(of:)` both firing off the same `currentIndex` mutation, and a rapid
    /// second navigation could plausibly land before the first one's `load()` task gets a chance to
    /// run at all. This flag is consumed synchronously, in `.onChange(of: currentIndex)` itself, so
    /// it can never be stale by the time the *next* `currentIndex` change reads it.
    @State private var isSeamlessChapterTransition = false
    /// Set right before `advanceReadAloudToNextChapter` commits a chapter change on read-aloud's own
    /// behalf -- `.onChange(of: currentIndex)` normally stops read-aloud on *any* chapter change
    /// (manual navigation while listening would desync speech from what's on screen, since a
    /// controller's `paragraphs` array is a snapshot taken at `start()`, not dynamically linked to
    /// `text`), but that exact same chapter change is what read-aloud crossing into the next chapter
    /// *is* here -- stopping it would undo the continuation `advanceReadAloudToNextChapter` just
    /// started. Consumed synchronously in `.onChange(of: currentIndex)`, same pattern as
    /// `isSeamlessChapterTransition`.
    @State private var isReadAloudAdvancing = false

    @AppStorage(ReaderSettingsKey.pageMarginTop) private var pageMarginTop: Double = 16
    @AppStorage(ReaderSettingsKey.pageMarginBottom) private var pageMarginBottom: Double = 16
    @AppStorage(ReaderSettingsKey.pageMarginLeading) private var pageMarginLeading: Double = 16
    @AppStorage(ReaderSettingsKey.pageMarginTrailing) private var pageMarginTrailing: Double = 16
    @AppStorage(ReaderSettingsKey.paragraphIndent) private var paragraphIndent: Int = 2

    private var isEyeCareActive: Bool {
        eyeCareEnabled || (eyeCareScheduleEnabled && EyeCareSchedule.isActive(
            startHour: eyeCareScheduleStartHour, endHour: eyeCareScheduleEndHour, now: scheduleTick
        ))
    }

    /// `resumeCharacterOffset` -- real usage feedback: reopening a book from the shelf always
    /// landed at the *start* of the last-read chapter, never the exact spot the user actually
    /// stopped at, even though `ShelfBook.lastReadCharacterOffset` already existed as a field --
    /// nothing ever wrote a real value into it (every call site hardcoded `characterOffset: 0`) or
    /// read it back on resume. This is that missing other half, threaded in from whichever call
    /// site knows the book's saved position (see `BookOpenerView`).
    init(
        source: BookSource, bookUrl: String, tocUrl: String, chapters: [BookChapter], currentIndex: Int,
        bookTitle: String, bookAuthor: String? = nil, resumeCharacterOffset: Int = 0, startsReadAloud: Bool = false,
        syncsCloudProgress: Bool = false
    ) {
        self.syncsCloudProgress = syncsCloudProgress
        self._pendingAutoReadAloud = State(initialValue: startsReadAloud)
        self._source = State(initialValue: source)
        self._bookUrl = State(initialValue: bookUrl)
        self._tocUrl = State(initialValue: tocUrl)
        self._chapters = State(initialValue: chapters)
        self._bookTitle = State(initialValue: bookTitle)
        self._bookAuthor = State(initialValue: bookAuthor)
        self._currentIndex = State(initialValue: currentIndex)
        self._pendingResumeCharacterOffset = State(initialValue: resumeCharacterOffset > 0 ? resumeCharacterOffset : nil)
    }

    /// WebDAV 同步阅读进度: whether opening takes over a position saved further on elsewhere --
    /// only when resuming from the shelf, never over a chapter or bookmark picked on purpose.
    private let syncsCloudProgress: Bool

    private var chapter: BookChapter { chapters[currentIndex] }
    private var paragraphs: [String] { text.components(separatedBy: "\n") }

    /// Real usage feedback, with a reference screenshot, pointed at a bottom-left "10/10" indicator
    /// showing which page of the current chapter you're on -- paginated mode already had this via
    /// `pagedPageProgress`, but `.scroll` mode showed only the chapter number, nothing about position
    /// *within* it, even though `pageLayout`/`currentPageIndexInChapter` (added for real progress
    /// tracking, see their own doc comments) already carry exactly that information.
    private var chapterProgressText: String {
        let chapterPart = "第 \(currentIndex + 1) / \(chapters.count) 章"
        if pageTurnStyle.isPaginated, let pagedPageProgress {
            return "\(chapterPart) · 第 \(pagedPageProgress.current) / \(pagedPageProgress.total) 页 · \(wholeBookProgressText)"
        }
        if let pageLayout, !pageLayout.pages.isEmpty {
            return "\(chapterPart) · 第 \(currentPageIndexInChapter + 1) / \(pageLayout.pages.count) 页 · \(wholeBookProgressText)"
        }
        return "\(chapterPart) · \(wholeBookProgressText)"
    }

    /// Whole-book reading percentage -- confirmed against Legado_Max's own `TextPage.readProgress`
    /// (`TextPage.kt:245-259`): `chapterIndex/chapterSize + (1/chapterSize)*(pageIndex+1)/pageSize`,
    /// one decimal place, with the same "never actually show 100.0% unless this really is the very
    /// last page of the very last chapter" clamp -- rounding tipping the number over to "100%" a
    /// page or two early reads as a bug once you notice it, same as it would in Legado.
    private var wholeBookProgressText: String {
        let chapterSize = chapters.count
        guard chapterSize > 0 else { return "0.0%" }
        let pageIndex: Int
        let pageSize: Int
        if pageTurnStyle.isPaginated, let pagedPageProgress {
            pageIndex = pagedPageProgress.current - 1
            pageSize = pagedPageProgress.total
        } else if let pageLayout, !pageLayout.pages.isEmpty {
            pageIndex = currentPageIndexInChapter
            pageSize = pageLayout.pages.count
        } else {
            pageIndex = 0
            pageSize = 0
        }
        guard pageSize > 0 else {
            return String(format: "%.1f%%", Double(currentIndex + 1) / Double(chapterSize) * 100)
        }
        let percent = Double(currentIndex) / Double(chapterSize)
            + (1 / Double(chapterSize)) * Double(pageIndex + 1) / Double(pageSize)
        let formatted = String(format: "%.1f%%", percent * 100)
        let isTrulyLast = currentIndex + 1 == chapterSize && pageIndex + 1 == pageSize
        return (formatted == "100.0%" && !isTrulyLast) ? "99.9%" : formatted
    }

    /// Drives the paginated-mode progress seekbar -- while a drag is in flight, shows the finger's
    /// live position (`pageSeekDragValue`) instead of the real current page, so the slider doesn't
    /// fight the user's touch; reverts to tracking `pagedPageProgress` once the drag ends and the
    /// actual jump (`pageJumpRequest`) has been sent. Matches Legado's real "page" progress-bar
    /// mode: jump immediately on release, no confirmation (confirmed via `ReadMenu.kt` research).
    private var pageSeekBinding: Binding<Double> {
        Binding(
            get: { pageSeekDragValue ?? Double((pagedPageProgress?.current ?? 1) - 1) },
            set: { pageSeekDragValue = $0 }
        )
    }

    /// Drives the `.chapter` progress-bar mode's seekbar -- same live-drag-position pattern as
    /// `pageSeekBinding`, just tracking `currentIndex` (whole book) instead of `pagedPageProgress`
    /// (one chapter).
    private var chapterSeekBinding: Binding<Double> {
        Binding(
            get: { chapterSeekDragValue ?? Double(currentIndex) },
            set: { chapterSeekDragValue = $0 }
        )
    }

    // `showsChapterSeekbar`/`showsPageSeekbar` and `chapterSeekbar`/`pageSeekbar` below are split out
    // of what used to be one `if progressBarBehavior == .chapter, chapters.count > 1 { ... } else if
    // progressBarBehavior == .page, pageTurnStyle.isPaginated, let pagedPageProgress, ... { ... }
    // else { ... }` directly inside the seekbar `HStack` -- that compiled locally but CI's real
    // `xcodebuild` (Release, whole-module optimization, a much stricter type-checker budget than
    // Windows `swift build` ever exercises on this cross-platform-only package) failed with "the
    // compiler is unable to type-check this expression in reasonable time": a multi-condition
    // `if`/`else if` mixing booleans and `let` bindings, each branch holding a `Slider` with its own
    // multi-line trailing closure, is a well-known trigger for that -- splitting the condition and
    // each branch's view into their own separately-typed properties is the standard fix, since it
    // gives the type-checker much smaller expressions to solve one at a time instead of one giant one.
    private var showsChapterSeekbar: Bool {
        progressBarBehavior == .chapter && chapters.count > 1
    }

    private var showsPageSeekbar: Bool {
        guard progressBarBehavior == .page, pageTurnStyle.isPaginated, let pagedPageProgress else { return false }
        return pagedPageProgress.total > 1
    }

    /// Matches Legado's real "chapter" mode: jumps only commit on release (`requestChapterJump`),
    /// gated behind a one-time-per-session confirmation -- see that function's doc comment.
    private var chapterSeekbar: some View {
        Slider(
            value: chapterSeekBinding, in: 0...Double(chapters.count - 1), step: 1,
            onEditingChanged: { isEditing in
                if !isEditing {
                    if let chapterSeekDragValue { requestChapterJump(to: Int(chapterSeekDragValue)) }
                    chapterSeekDragValue = nil
                }
            }
        )
    }

    private var pageSeekbar: some View {
        Slider(
            value: pageSeekBinding, in: 0...Double((pagedPageProgress?.total ?? 1) - 1), step: 1,
            onEditingChanged: { isEditing in
                if !isEditing {
                    if let pageSeekDragValue { pageJumpRequest = Int(pageSeekDragValue) }
                    pageSeekDragValue = nil
                }
            }
        )
    }

    /// Matches Legado's real "chapter" progress-bar mode (`ReadMenu.kt`'s `onStopTrackingTouch`):
    /// a chapter jump is a much bigger, harder-to-undo action than a within-chapter page jump, so
    /// the *first* one in a reading session asks for confirmation; once confirmed,
    /// `hasConfirmedChapterJumpThisSession` skips the prompt for the rest of this reader instance's
    /// lifetime, exactly like Legado's own `confirmSkipToChapter` flag.
    private func requestChapterJump(to index: Int) {
        guard chapters.indices.contains(index), index != currentIndex else { return }
        if hasConfirmedChapterJumpThisSession {
            goTo(index)
        } else {
            pendingChapterJumpIndex = index
        }
    }

    // `body`'s modifier chain is split into `stage1`/`stage2`/(the final `return`) purely to keep CI's
    // real `xcodebuild` (Release, whole-module optimization) type-checker from timing out on it as
    // one giant expression -- confirmed to actually happen this session ("the compiler is unable to
    // type-check this expression in reasonable time"), and Windows `swift build` can't reproduce or
    // catch it since it only ever compiles the cross-platform package, never this app target. Each
    // stage gets its own independently-inferred `some View` type instead of one combined one; no
    // modifier's content or order changes at all, this is a pure compile-time-cost split.
    var body: some View {
        let stage1Typed = Group {
            if pageTurnStyle.isPaginated {
                PagedChapterReaderView(
                    text: text,
                    style: pageTurnStyle,
                    fontSize: fontSize,
                    fontName: fontName,
                    lineSpacing: lineSpacing,
                    paragraphSpacing: paragraphSpacing,
                    textColor: theme.textColor(for: colorScheme, customText: Color(hex: customThemeTextHex)),
                    backgroundColor: theme.backgroundColor(for: colorScheme, customBackground: Color(hex: customThemeBackgroundHex)),
                    highlightRules: highlightRules,
                    readAloudParagraphIndex: isReadAloudSpeaking ? readAloudCurrentParagraphIndex : nil,
                    initialAnchor: pageAnchor,
                    pageTurnRequest: $pageTurnRequest,
                    pageJumpRequest: $pageJumpRequest,
                    touchSlop: touchSlop,
                    onTapMiddle: { isChromeVisible.toggle() },
                    onRequestPreviousChapter: {
                        // Paging back past chapter 1's first page shows the book's own page, same
                        // as scrolling up past it in scroll mode.
                        if currentIndex == 0 {
                            withAnimation(.easeInOut(duration: 0.25)) { isShowingPagedBookInfo = true }
                        } else {
                            goTo(currentIndex - 1, anchor: .last)
                        }
                    },
                    onRequestNextChapter: { goTo(currentIndex + 1) },
                    onPageChanged: { current, total in
                        pagedPageProgress = (current, total)
                        noteReadingActivity()
                    },
                    onFirstParagraphChanged: { pagedFirstParagraphIndex = $0 },
                    resolveTap: { resolvePagedTap(at: $0) },
                    imageSource: source,
                    imageReferer: chapter.url,
                    imageHits: imageHits,
                    onViewImage: { viewedImage = ViewedChapterImage(address: $0) },
                    annotations: currentChapterAnnotations,
                    onSelectText: { openTextSelection(for: $0, isCurrentChapter: true) },
                    onEditAnnotation: { id in editingAnnotation = annotations.first { $0.id == id } }
                )
            } else {
                scrollModeBody()
            }
        }
        .background {
            ReaderBackgroundView(color: theme.backgroundColor(for: colorScheme, customBackground: Color(hex: customThemeBackgroundHex)))
                .ignoresSafeArea()
        }
        // A downloadable font (宋体/楷体/...) has to be fetched once and re-activated every launch
        // before it can be measured or drawn; until then the system font is used.
        .task(id: fontName) {
            guard !ReaderFontOption.isInstalled(fontName) else { return }
            fontDownloadProgress = 0
            let ok = await ReaderFontOption.ensureAvailable(fontName) { value in
                Task { @MainActor in fontDownloadProgress = value }
            }
            fontDownloadProgress = nil
            if ok { fontActivation += 1 }
        }
        .overlay(alignment: .top) {
            if let fontDownloadProgress {
                Label("正在下载字体 \(ReaderFontOption.displayName(for: fontName)) \(Int(fontDownloadProgress * 100))%", systemImage: "arrow.down.circle")
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.top, 60)
            }
        }
        .overlay {
            if isLoading {
                ProgressView()
            } else if let verificationRequest {
                HumanVerificationPrompt(request: verificationRequest) { await load() }
            } else if let errorMessage {
                ContentUnavailableView("加载失败", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            }
        }
        // A warm, hit-testing-disabled tint layered on top of whichever theme is active -- eye
        // care is a filter you can combine with any theme, not a theme choice of its own.
        .overlay {
            if isEyeCareActive {
                Color(red: 1, green: 0.65, blue: 0.2)
                    .opacity(eyeCareIntensity * 0.35)
                    .allowsHitTesting(false)
            }
        }
        // 翻页 modes: the book-info page in front of chapter 1, covering the page until it's
        // tapped or swiped forward.
        .overlay {
            if isShowingPagedBookInfo && pageTurnStyle.isPaginated {
                GeometryReader { geo in
                    ScrollView {
                        bookInfoPage(size: CGSize(
                            width: max(geo.size.width - pageMarginLeading - pageMarginTrailing, 0),
                            height: max(geo.size.height - pageMarginTop - pageMarginBottom, 0)
                        ))
                        .padding(EdgeInsets(top: pageMarginTop, leading: pageMarginLeading, bottom: pageMarginBottom, trailing: pageMarginTrailing))
                    }
                    .scrollIndicators(.hidden)
                }
                .background {
                    ReaderBackgroundView(color: theme.backgroundColor(for: colorScheme, customBackground: Color(hex: customThemeBackgroundHex)))
                        .ignoresSafeArea()
                }
                .contentShape(Rectangle())
                .onTapGesture { hidePagedBookInfo() }
                .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                    if value.translation.width < -40 || value.translation.height < -40 { hidePagedBookInfo() }
                })
                .transition(.move(edge: .leading))
            }
        }
        // Short confirmations (缓存完成 ...). The floating 刷新/换源/缓存/听 row lives in the bottom
        // chrome now, see `floatingActionsRow`.
        .overlay(alignment: .top) {
            if let readerToast {
                Text(readerToast)
                    .font(.caption)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.top, 100)
                    .transition(.opacity)
            }
        }
        .onReceive(scheduleTimer) {
            scheduleTick = $0
            saveReadingProgress()
            readingTime.save(to: env.readingTimeStore, bookName: bookTitle, author: bookAuthor ?? "")
        }
        // `.overlay`, not `.safeAreaInset` -- real usage feedback: opening/closing the menu was
        // visibly shifting where the text sat on screen, because `.safeAreaInset` *reserves* space
        // for its content, shrinking the reading area (and reflowing every line in it) every time
        // the menu toggled. An overlay draws on top of the reading area without changing its size at
        // all -- the menu can cover the last few lines of text while it's open, which is fine, but
        // the lines that stay visible never move. Paired with the matching `.overlay(alignment:
        // .top)` fix above for the same reason on the top bar.
        .overlay(alignment: .bottom) {
            if isChromeVisible {
                VStack(alignment: .trailing, spacing: 8) {
                // 刷新 / 换源 / 缓存 pills and the 听 button float just above the menu bar, as in
                // the reference reader (they used to sit in a separate overlay underneath the bar).
                if !isReadAloudSpeaking {
                    floatingActionsRow
                        .padding(.trailing, 16)
                }
                VStack(spacing: 10) {
                    // Toggled by the "亮度" icon below, not shown permanently -- matches the
                    // reference reading app the user pointed at directly (a screenshot of its menu
                    // has no always-on brightness row; brightness is one of the 4 primary icons and
                    // only reveals a slider on demand).
                    if isBrightnessVisible {
                        HStack(spacing: 12) {
                            Image(systemName: "sun.min")
                            Slider(value: $screenBrightness, in: 0...1)
                                .onChange(of: screenBrightness) { _, newValue in
                                    UIScreen.main.brightness = CGFloat(newValue)
                                }
                            Image(systemName: "sun.max")
                        }
                    }

                    if isReadAloudSpeaking {
                        readAloudBar
                    }

                    // Chapter-progress row -- prev/next chapter text flanking a real draggable
                    // seekbar, matching the reference app's own prominent progress bar in this exact
                    // position. Which of the two `ProgressBarBehavior` modes actually gets a working
                    // slider here depends on `pageTurnStyle`: `.page` mode's slider needs
                    // `pagedPageProgress` (only paginated styles produce that -- `.scroll` mode
                    // tracks a real page position too via `currentPageIndexInChapter`, but wiring a
                    // seekbar to it, jump-to-page without a smooth scroll through what's skipped, is
                    // a separate feature this doesn't attempt); `.chapter` mode only needs
                    // `chapters.count`, so it works in both page-turn styles.
                    HStack(spacing: 4) {
                        // `.padding` + `.contentShape(Rectangle())` so the tappable area is a real
                        // ~44pt-tall button, not just the tiny `.caption`-sized text glyphs -- same
                        // "too small to reliably tap" feedback as the top bar's icons.
                        Button("上一章") { goToPreviousChapter() }
                            .font(.caption)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 8)
                            .contentShape(Rectangle())
                            .disabled(currentIndex <= 0)

                        if showsChapterSeekbar {
                            chapterSeekbar
                        } else if showsPageSeekbar {
                            pageSeekbar
                        } else {
                            Text(chapterProgressText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                        }

                        Button("下一章") { goToNextChapter() }
                            .font(.caption)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 8)
                            .contentShape(Rectangle())
                            .disabled(currentIndex >= chapters.count - 1)
                    }

                    // Inline expanding panel -- toggled by the "设置" icon just below, in place of
                    // that icon opening `ReaderMoreSettingsSheet` directly. Real usage feedback
                    // pointed at a reference reading app whose "设置" doesn't cover the screen with a
                    // modal at all: the page itself grows a quick-controls panel right above the
                    // primary icon row (theme swatches, font-size/line-spacing steppers, then 4
                    // shortcuts), and only "更多" underneath that reaches the deeper, less-frequently
                    // -touched settings (语速/简繁转换/护眼/触控灵敏度/净化规则报告) that still live
                    // in the full `ReaderMoreSettingsSheet`.
                    if isSettingsPanelVisible {
                        inlineSettingsPanel()
                    }

                    // Bottom-most primary-function row -- matches the reference reading app's own
                    // 4-icon row exactly (目录/亮度/深色/设置), not Legado_Max's stock 目录/朗读/
                    // 界面/设置: the user pointed at a real screenshot of the app they like using,
                    // which weighs more than what the Legado source code documents. 朗读 gets its
                    // own floating quick button instead (see `body`'s `.overlay`, matching that same
                    // reference screenshot's floating "听" button); 界面 now opens from inside
                    // "设置" (its first row) instead of claiming a 5th icon slot; 搜索本书内 and
                    // 自动翻页/自动滚动 moved into the top bar's "…" overflow to keep this row to
                    // exactly the 4 the reference shows.
                    HStack {
                        bottomFunctionButton(icon: "list.bullet", label: "目录") {
                            openTocClosingMenus()
                        }
                        Spacer()
                        bottomFunctionButton(icon: isBrightnessVisible ? "sun.max.fill" : "sun.max", label: "亮度") {
                            isBrightnessVisible.toggle()
                        if isBrightnessVisible { isSettingsPanelVisible = false }
                            if isBrightnessVisible { isSettingsPanelVisible = false }
                        }
                        Spacer()
                        bottomFunctionButton(icon: theme == .night ? "moon.fill" : "moon", label: "深色") {
                            theme = theme == .night ? .day : .night
                        }
                        Spacer()
                        bottomFunctionButton(icon: "gearshape", label: "设置") {
                            isSettingsPanelVisible.toggle()
                        if isSettingsPanelVisible { isBrightnessVisible = false }
                            if isSettingsPanelVisible { isBrightnessVisible = false }
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
                }
            } else {
                // A slim, always-on footer (chapter title/progress) even while the rest of the
                // chrome is hidden -- confirmed against Legado_Max's real `ReadView`/`PageView`
                // that its reading screen is never truly blank by default: a low-contrast footer
                // with chapter name + page count stays up regardless of menu state, and only the
                // *menu* (brightness/buttons/settings) is fully absent until tapped. Previously
                // this reader dropped the progress text entirely the moment chrome was hidden, so
                // there was no way to glance at "where am I" without reopening the whole menu.
                VStack(spacing: 8) {
                    // Real usage feedback: once 听书 started there was no visible way to pause or
                    // stop it -- the controls only existed inside the (hidden) menu. While reading
                    // aloud, the player bar now stays on screen with the menu closed too.
                    if isReadAloudSpeaking {
                        readAloudBar
                            .padding(.horizontal, 12)
                    }
                    // 页脚 (页眉页脚 settings): page + progress | time + battery by default.
                    if tipLayout.showFooter {
                        ReaderTipBar(
                            left: tipLayout.footerLeft, center: tipLayout.footerCenter, right: tipLayout.footerRight,
                            context: tipContext
                        )
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(.ultraThinMaterial)
                    }
                }
            }
        }
        // Each stage is type-erased: SwiftUI nests every modifier one level deeper in the view's
        // type, and with ~60 of them the Swift runtime's type decoding ran the iPhone's 1 MB main
        // thread stack out the moment the reader was pushed (EXC_BAD_ACCESS in decodeMangledType,
        // only on a real phone -- the simulator's stack is bigger). AnyView keeps each piece shallow.
        let stage1 = AnyView(stage1Typed)
        let stage2Typed = stage1
            .navigationTitle(displayTitle(at: currentIndex))
            .navigationBarTitleDisplayMode(.inline)
        // Permanently hidden (not conditional on `isChromeVisible`) -- a custom `.overlay(alignment:
        // .top)` below draws the same buttons instead. Toggling the *native* bar's visibility was
        // the other half of the "menu open/closed changes where the safe area starts, so the text
        // itself visibly shifts" bug real usage feedback flagged (`.safeAreaInset` on the bottom was
        // the other half, fixed the same way just below): showing/hiding a real navigation bar
        // changes how much vertical space is reserved above the content, which is exactly the kind
        // of layout-affecting toggle that has to go if the reading area's size is to stay constant
        // regardless of chrome state. An overlay draws on top without reserving any space at all.
        .toolbar(.hidden, for: .navigationBar)
        // The reader is meant to take over the whole screen -- real usage feedback was that the
        // main app's 书架/发现/订阅/我的 tab bar was still visible at the bottom while reading,
        // underneath (and confusingly separate from) this reader's own bottom chrome. Pushing a
        // view via `NavigationLink` inside a `TabView`'s tab keeps the tab bar showing by default
        // unless a pushed view explicitly hides it, which nothing in this app did before.
        .toolbar(.hidden, for: .tabBar)
        .overlay(alignment: .top) {
            if isChromeVisible {
                HStack(spacing: 8) {
                    // Real usage feedback: these top-bar icons were too small to reliably tap --
                    // only the bare SF Symbol glyph itself was tappable (maybe 20pt), well under
                    // Apple's own 44x44pt minimum touch-target guidance. `.frame(width: 44, height:
                    // 44).contentShape(Rectangle())` on every icon here (and the bottom bar's) makes
                    // the whole 44x44 square tappable, not just the visible glyph inside it.
                    Button {
                        requestExit()
                    } label: {
                        Image(systemName: "chevron.left")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    Text(displayTitle(at: currentIndex))
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    // The reference reader's top bar: open this chapter's web page in the in-app
                    // browser (also the way through a site's 人机验证), the book's detail page, and a
                    // one-tap bookmark.
                    Button {
                        isShowingChapterWebPage = true
                    } label: {
                        Image(systemName: "link")
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(chapterWebURL == nil)
                    .accessibilityLabel("打开网页")
                    Button {
                        isShowingBookDetail = true
                    } label: {
                        Image(systemName: "info.circle")
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("书籍详情")
                    Button {
                        Task { await toggleBookmark() }
                    } label: {
                        Image(systemName: isCurrentChapterBookmarked ? "bookmark.fill" : "bookmark")
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(isCurrentChapterBookmarked ? "移除书签" : "加入书签")
                    Menu {
                        Button {
                            isShowingChangeSource = true
                        } label: {
                            Label("换源（整本书）", systemImage: "arrow.triangle.2.circlepath")
                        }
                        Button {
                            isShowingChapterSourceSwitch = true
                        } label: {
                            Label("本章换源", systemImage: "doc.badge.arrow.up")
                        }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    Menu {
                        Button {
                            Task { await toggleBookmark() }
                        } label: {
                            Label(
                                isCurrentChapterBookmarked ? "移除书签" : "加入书签",
                                systemImage: isCurrentChapterBookmarked ? "bookmark.fill" : "bookmark"
                            )
                        }
                        Button {
                            isShowingContentEdit = true
                        } label: {
                            Label("编辑正文", systemImage: "pencil")
                        }
                        Button {
                            paragraphMenuText = ""
                            isShowingContentSearch = true
                        } label: {
                            Label("搜索本书内", systemImage: "magnifyingglass")
                        }
                        Button {
                            isShowingReplaceRules = true
                        } label: {
                            Label("替换净化", systemImage: "wand.and.stars")
                        }
                        Button {
                            if pageTurnStyle.isPaginated {
                                toggleAutoPage()
                            } else {
                                toggleAutoScroll()
                            }
                        } label: {
                            let isRunning = pageTurnStyle.isPaginated ? isAutoPaging : isAutoScrolling
                            Label(
                                isRunning ? "停止自动翻页" : "自动翻页",
                                systemImage: isRunning ? "pause.circle" : "play.circle"
                            )
                        }
                        Button {
                            isShowingAISummary = true
                        } label: {
                            Label("AI 摘要", systemImage: "sparkles")
                        }
                        Button {
                            paragraphMenuText = ""
                            isShowingDictLookup = true
                        } label: {
                            Label("查词", systemImage: "character.book.closed")
                        }
                        Button {
                            paragraphMenuText = ""
                            isShowingWebSearch = true
                        } label: {
                            Label("网页搜索", systemImage: "globe")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .background(.bar)
            } else {
                // Matches the reference reading app's chrome-hidden state: a slim chapter-name
                // readout stays up top even with the rest of the menu gone (paired with the
                // symmetric bottom-edge footer below).
                // 页眉 (页眉页脚 settings): chapter | book by default.
                if tipLayout.showHeader {
                    ReaderTipBar(
                        left: tipLayout.headerLeft, center: tipLayout.headerCenter, right: tipLayout.headerRight,
                        context: tipContext
                    )
                    .padding(.horizontal)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isChromeVisible)
        // Real usage feedback: after adjusting something in 设置 and closing the menu, the next
        // time the menu opened it came back still showing the settings panel instead of the normal
        // menu. Closing the menu now always resets it to its default state.
        .onChange(of: isChromeVisible) { _, visible in
            if !visible {
                isSettingsPanelVisible = false
                isBrightnessVisible = false
            }
        }
        // Keyed on source+index (not just index) so switching source always triggers a reload even
        // on the rare occasion the new chapter index happens to numerically match the old one --
        // `.task(id:)` only refires when its id value actually changes.
        .task(id: "\(source.bookSourceUrl)#\(currentIndex)") { await load() }
        .task(id: bookUrl) {
            isBookInShelf = (try? await env.shelfStore.book(bookUrl: bookUrl)) != nil
        }
        .confirmationDialog(
            "把《\(bookTitle)》放入书架？", isPresented: $isShowingAddToShelfPrompt, titleVisibility: .visible
        ) {
            Button("放入书架") {
                Task {
                    await addCurrentBookToShelf()
                    dismiss()
                }
            }
            Button("不放入，直接退出", role: .destructive) { dismiss() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("不放入书架的话，这次读到哪里不会被记住。")
        }
        .task(id: "\(bookUrl)#\(currentIndex == 0)") {
            if currentIndex == 0 { await loadBookInfoForCover() }
        }
        .task { httpTTSEngines = (try? await env.httpTTSEngineStore.all()) ?? [] }
        let stage2 = AnyView(stage2Typed)
        let stage3Typed = stage2
            .sheet(isPresented: $isShowingStyleSheet) {
            ReaderStyleSheet()
        }
        .sheet(isPresented: $isShowingMoreSettings) {
            ReaderMoreSettingsSheet()
        }
        .sheet(isPresented: $isShowingTapZoneConfig) {
            NavigationStack {
                TapZoneConfigView(initialMode: pageTurnStyle.isPaginated ? .paged : .scroll)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { isShowingTapZoneConfig = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $isShowingReplaceRules) {
            NavigationStack {
                ReplaceRuleListView()
            }
        }
        .sheet(isPresented: $isShowingChangeSource) {
            NavigationStack {
                ChangeSourceView(
                    currentBookSourceUrl: source.bookSourceUrl, bookName: bookTitle, bookAuthor: bookAuthor
                ) { newSource, match in
                    await switchSource(to: newSource, match: match)
                }
            }
        }
        .sheet(isPresented: $isShowingChapterSourceSwitch) {
            NavigationStack {
                ChangeSourceView(
                    currentBookSourceUrl: source.bookSourceUrl, bookName: bookTitle, bookAuthor: bookAuthor
                ) { newSource, match in
                    await switchChapterSource(to: newSource, match: match)
                }
            }
        }
        .sheet(item: $chapterSourcePicker) { context in
            ChapterSourcePickerView(context: context) { chosen in
                await commitChapterSourcePick(
                    source: context.source, chapters: context.chapters, originalIndex: context.originalIndex, chosen: chosen
                )
            }
        }
        .overlay {
            ReaderTocDrawerView(
                isPresented: $isShowingToc,
                chapters: chapters.map {
                    ReaderTocDrawerView.ChapterItem(
                        id: $0.index, title: $0.title, isVolume: $0.isVolume, isVip: $0.isVip, isPay: $0.isPay, wordCount: $0.wordCount
                    )
                },
                currentIndex: currentIndex,
                bookIdentifier: bookUrl,
                bookmarkStore: env.bookmarkStore,
                matchedReplaceRules: matchedReplaceRules,
                searchScopeNotice: "仅搜索已下载缓存的章节，未下载的章节不在搜索范围内",
                loadChaptersForSearch: loadCachedChaptersForSearch,
                loadDownloadedIndices: { (try? await env.chapterCacheStore.downloadedIndices(bookUrl: bookUrl)) ?? [] },
                onSelectChapter: { index, offset in
                    if let offset, offset > 0 { pendingResumeCharacterOffset = offset }
                    goTo(index)
                },
                purifyTitles: { titles in
                    let rules = (try? await env.replaceRuleStore.enabled()) ?? []
                    let bookName = bookTitle
                    let sourceUrl = source.bookSourceUrl
                    return await Task.detached(priority: .userInitiated) {
                        ReplaceRuleApplier.applyToTitles(rules, titles: titles, bookName: bookName, sourceUrl: sourceUrl)
                    }.value
                },
                annotationSource: AnnotationTabSource(
                    store: env.annotationStore, bookKey: bookUrl, bookTitle: bookTitle, bookAuthor: bookAuthor ?? "",
                    onChange: { Task { await reloadAnnotations() } }
                )
            )
        }
        .sheet(isPresented: $isShowingContentSearch) {
            ChapterContentSearchView(
                loadChapters: { await loadCachedChaptersForSearch() },
                onSelect: { index in goTo(index) },
                scopeNotice: "仅搜索已下载缓存的章节，未下载的章节不在搜索范围内",
                initialKeyword: paragraphMenuText
            )
        }
        .sheet(isPresented: $isShowingAISummary) {
            AIChapterSummaryView(chapterTitle: chapter.title, chapterText: text)
        }
        .sheet(isPresented: $isShowingDictLookup) {
            DictLookupView(initialWord: paragraphMenuText)
        }
        .fullScreenCover(item: $viewedImage) { image in
            ChapterImageViewer(address: image.address, source: source, referer: chapter.url)
        }
        .sheet(isPresented: $isShowingContentEdit) {
            ChapterEditView(source: source, chapter: chapter, bookUrl: bookUrl, currentText: text) { edited in
                text = edited
            }
        }
        .sheet(isPresented: $isShowingWebSearch) {
            WebSearchPanelView(initialQuery: paragraphMenuText)
        }
        .sheet(isPresented: $isShowingChapterWebPage, onDismiss: {
            // Back from the web page (often after passing a 人机验证): retry the chapter if it
            // hadn't loaded.
            if errorMessage != nil || verificationRequest != nil || text.isEmpty { refreshChapter() }
        }) {
            NavigationStack {
                WebBookBrowserView(initialURL: chapterWebURL)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { isShowingChapterWebPage = false }
                        }
                    }
            }
        }
        .sheet(item: $textSelection, onDismiss: runPendingSelectionAction) { context in
            SelectableTextSheet(
                title: context.title, text: context.text, initialSelection: context.selection, fontSize: CGFloat(fontSize),
                allowsAnnotations: context.paragraphIndex != nil
            ) { action, selected, range in
                pendingSelectionAction = (action, selected, range, context.paragraphIndex)
            }
        }
        .sheet(item: $editingAnnotation) { annotation in
            AnnotationEditView(annotation: annotation, onSave: { saveAnnotation($0) }, onDelete: { deleteAnnotation($0) })
        }
        .task(id: bookUrl) { await reloadAnnotations() }
        let stage3 = AnyView(stage3Typed)
        return stage3
        .sheet(isPresented: $isShowingBookDetail) {
            NavigationStack {
                BookDetailView(source: source, bookUrl: bookUrl, fallbackName: bookTitle, fallbackAuthor: bookAuthor)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { isShowingBookDetail = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $isShowingReplaceRuleSeed) {
            // `rule:` non-nil pre-fills the form with the pressed paragraph's text as the match
            // pattern (as plain text, not regex -- an arbitrary paragraph excerpt is almost never
            // meant literally as a regex) -- this rule was never actually persisted, so `onSave`
            // still goes through `.add`, exactly like `ReplaceRuleListView`'s own "新建" flow.
            // Accepted, minor cosmetic mismatch: `ReplaceRuleEditView` shows "编辑规则" as its title
            // for any non-nil `rule`, including this seeded-but-unsaved one.
            // Seeded like the reference app's 「根据选中文字创建规则」: named after the text, in the
            // 选中文字 group, limited to this book until changed.
            let seedText = paragraphMenuText.trimmingCharacters(in: .whitespacesAndNewlines)
            ReplaceRuleEditView(
                rule: ReplaceRule(
                    name: String(seedText.prefix(20)), group: "选中文字", pattern: ReplaceRulePattern.exact(seedText),
                    isRegex: false, scope: bookTitle
                ),
                seed: .init(text: seedText, bookName: bookTitle, sourceName: source.bookSourceName, sourceUrl: source.bookSourceUrl)
            ) { newRule in
                Task {
                    try? await env.replaceRuleStore.add(newRule)
                    await load()
                }
            }
        }
        .sheet(isPresented: $isShowingParagraphShareSheet) {
            ShareSheet(items: [paragraphMenuText])
        }
        .alert(
            "章节跳转确认", isPresented: Binding(get: { pendingChapterJumpIndex != nil }, set: { if !$0 { pendingChapterJumpIndex = nil } })
        ) {
            Button("取消", role: .cancel) { pendingChapterJumpIndex = nil }
            Button("确定") {
                if let index = pendingChapterJumpIndex {
                    hasConfirmedChapterJumpThisSession = true
                    goTo(index)
                }
                pendingChapterJumpIndex = nil
            }
        } message: {
            Text("确定要跳转章节吗？")
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = keepScreenOn
            startVolumeButtonPagingIfEnabled()
            // Confirmed against Legado_Max's own `BaseReadAloudService.nextChapter()` that real
            // read-aloud crosses chapter boundaries automatically -- see `advanceReadAloudToNextChapter`
            // and `ReadAloudController.onReachedEnd`'s own doc comments for the full picture.
            // Reassigning on every `.onAppear` is harmless (idempotent); simplest place to wire this
            // up given these are `@StateObject`s constructed before `self` exists to close over.
            readAloud.onReachedEnd = { advanceReadAloudToNextChapter() }
            httpReadAloud.onReachedEnd = { advanceReadAloudToNextChapter() }
            noteReadingActivity()
            OrientationLock.mask = screenOrientationLock.mask
            OrientationLock.applyToActiveScene()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            stopReadAloud()
            stopAutoScroll()
            stopAutoPage()
            volumeButtonController.stop()
            flingDriver.stop()
            pendingPageStepTask?.cancel()
            pendingPageStepTask = nil
            saveReadingProgress()
            readingTime.save(to: env.readingTimeStore, bookName: bookTitle, author: bookAuthor ?? "", pause: true)
            pushCloudProgress()
            // Matches Legado_Max's `BaseReadBookActivity` only ever calling `setOrientation()` on
            // itself -- leaving the reader hands orientation control back to whatever the rest of the
            // app (书架/发现/我的) uses, rather than the lock leaking into every other screen.
            OrientationLock.mask = .allButUpsideDown
            OrientationLock.applyToActiveScene()
        }
        .onChange(of: screenOrientationLock) { _, newValue in
            OrientationLock.mask = newValue.mask
            OrientationLock.applyToActiveScene()
        }
        // `.onDisappear` alone only covers leaving the reader *within* the app (back button, TOC nav,
        // etc.) -- it never fires for backgrounding the app itself (home button/app switch/incoming
        // call), which SwiftUI treats as the view staying mounted, just not visible. Real usage
        // feedback: reading to the middle of a chapter then leaving the app (not tapping back) and
        // reopening it later landed back on the chapter's first page -- the only other save path was
        // the 60s `scheduleTimer` tick, so anyone backgrounding sooner than that lost their exact spot
        // even though the chapter-level position was remembered fine. Any transition away from
        // `.active` (backgrounding or the app being interrupted) now saves immediately too.
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                saveReadingProgress()
                readingTime.save(to: env.readingTimeStore, bookName: bookTitle, author: bookAuthor ?? "", pause: true)
                pushCloudProgress()
            } else {
                readingTime.activity()
            }
        }
        .onChange(of: keepScreenOn) { _, newValue in
            UIApplication.shared.isIdleTimerDisabled = newValue
        }
        .onChange(of: volumeKeyPageEnabled) { _, isEnabled in
            if isEnabled {
                startVolumeButtonPagingIfEnabled()
            } else {
                volumeButtonController.stop()
            }
        }
        .onChange(of: readAloudRate) { _, newValue in
            // AVSpeechSynthesizer can't change an utterance's rate mid-speech -- this takes effect
            // starting with the next paragraph, not a jarring restart of the current one.
            readAloud.setRate(Float(newValue))
        }
        // `.scroll` mode's own equivalent of `PagedChapterReaderView`'s `.onChange(of:
        // readAloudParagraphIndex)` (which already does exactly this for its own 4 paginated styles)
        // -- confirmed against Legado_Max's `ReadBookActivity.applyReadAloudProgress` that real
        // read-aloud drives the visible page/scroll position to follow along as it speaks, not just
        // highlight whatever already happens to be on screen. Without this, `pageBlock`'s highlight
        // (`readAloudCurrentParagraphIndex`) would silently scroll off-screen the moment speech moved
        // past whatever page was showing when playback started, with nothing bringing it back.
        .onChange(of: readAloudCurrentParagraphIndex) { _, newValue in
            if isReadAloudSpeaking { noteReadingActivity() }
            guard isReadAloudSpeaking, !pageTurnStyle.isPaginated, let pageLayout else { return }
            let targetPage = pageLayout.pageIndex(forParagraphIndex: newValue)
            guard pageLayout.pages.indices.contains(targetPage), targetPage != currentPageIndexInChapter else { return }
            currentPageIndexInChapter = targetPage
            flingDriver.stop()
            dragOffset = 0
            saveReadingProgress()
        }
        .onChange(of: currentIndex) { _, _ in
            // Chapter navigation invalidates whatever was being read from the old chapter's text --
            // a controller's `paragraphs` array is a snapshot taken at `start()`, not dynamically
            // linked to `text`, so continuing to speak it after `text` moved on to a different
            // chapter would desync speech from what's on screen. `isReadAloudAdvancing` is the one
            // exception: that flag means read-aloud itself is *why* `currentIndex` just changed
            // (`advanceReadAloudToNextChapter` already started the next chapter's speech), so
            // stopping here would immediately undo the continuation it just began.
            if isReadAloudAdvancing {
                isReadAloudAdvancing = false
            } else {
                stopReadAloud()
            }
            // Same reasoning as read-aloud: an auto-scroll loop mid-flight is walking pages that
            // belonged to the chapter that just got replaced, so it has to stop too rather than
            // silently continuing to scroll a chapter that no longer matches its state.
            stopAutoScroll()
            pagedPageProgress = nil
            // A seamless preview-commit (see `commitToNextChapterPreview`/`commitToPrevChapterPreview`)
            // already set `dragOffset`/`currentPageIndexInChapter` correctly itself (that's the whole
            // point of committing seamlessly -- the drag that caused the crossing carries straight
            // through with no reset at all). Only an actual hard jump (`goTo`: TOC/search/bookmark, a
            // 下一章/上一章 tap when no preview was ready, resuming a book on launch) needs the reading
            // position reset to the top of the newly-loaded chapter -- `repaginateForScroll` sets
            // `currentPageIndexInChapter` itself once that chapter's real pagination lands, so this
            // only needs to clear the *drag* state so nothing carries over from whatever chapter was
            // showing a moment ago.
            if isSeamlessChapterTransition {
                isSeamlessChapterTransition = false
            } else {
                flingDriver.stop()
                pendingPageStepTask?.cancel()
                pendingPageStepTask = nil
                dragOffset = 0
            }
        }
    }

    /// Volume Up steps back, Volume Down steps forward -- Legado's own convention wasn't confirmed
    /// during research (its volume-key handling just maps to the same "previous/next" actions a
    /// paginated reader already has, without a documented up/down convention to match exactly), so
    /// this picked the mapping that reads as intuitive for a reading gesture (down = further into
    /// the content) rather than copying an unverified assumption.
    private func startVolumeButtonPagingIfEnabled() {
        guard volumeKeyPageEnabled else { return }
        guard let window = Self.keyWindow() else { return }
        volumeButtonController.onVolumeUp = { handleVolumeKeyTurn(direction: -1) }
        volumeButtonController.onVolumeDown = { handleVolumeKeyTurn(direction: 1) }
        volumeButtonController.start(in: window)
    }

    private func handleVolumeKeyTurn(direction: Int) {
        guard !pageTurnStyle.isPaginated else {
            pageTurnRequest = direction > 0 ? .next : .previous
            return
        }
        animatedPageStep(direction: direction)
    }

    private static func keyWindow() -> UIView? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    /// `.last` is honored by both paginated mode (see `PagedChapterReaderView`'s doc comment) and
    /// `.scroll` mode (`repaginateForScroll` lands on the new chapter's last page instead of its
    /// first) -- for continuing to page backward past a chapter's first page, matching where a
    /// physical book would be; every other caller (explicit chapter-list/search/bookmark jumps, and
    /// `goToNextChapter`/`goToPreviousChapter`'s own fallback when no preview is ready yet) wants the
    /// default `.first`. A full reload: fetches fresh content over the network/cache and re-paginates
    /// from scratch, unlike the seamless preview-commit `goToNextChapter`/`goToPreviousChapter`
    /// prefer when possible.
    private func goTo(_ index: Int, anchor: PageAnchor = .first) {
        guard chapters.indices.contains(index) else { return }
        // An explicit jump (buttons/TOC/search/bookmark) invalidates whatever was queued as "the
        // chapter before/after wherever I currently am" -- if either is stale, `loadPrevChapterPreview`/
        // `loadNextChapterPreview` (called again at the end of the resulting `load()`) fetch the
        // right ones for the new position instead.
        prevChapterPreview = nil
        nextChapterPreview = nil
        pageAnchor = anchor
        currentIndex = index
    }

    /// Prefers a seamless commit over `goTo`'s full reload for the toolbar's 下一章 button and the
    /// matching tap zone -- `nextChapterPreview` is usually already sitting there fully fetched and
    /// paginated (prefetched the moment the current chapter loaded), so committing it directly avoids
    /// a wasted refetch of content the reader already has. Falls back to `goTo` only when no ready
    /// preview exists yet (tapping faster than prefetch keeps up, paginated mode, or this is the
    /// last chapter).
    private func goToNextChapter() {
        if let preview = nextChapterPreview, preview.pageLayout != nil {
            commitToNextChapterPreview(preview, arrivingAtPageIndex: 0)
        } else {
            goTo(currentIndex + 1)
        }
    }

    /// Exact mirror of `goToNextChapter`, facing backward, for the toolbar's 上一章 button and its
    /// tap zone.
    private func goToPreviousChapter() {
        if let preview = prevChapterPreview, preview.pageLayout != nil {
            commitToPrevChapterPreview(preview, arrivingAtPageIndex: 0)
        } else {
            goTo(currentIndex - 1)
        }
    }

    // MARK: - Read-aloud routing
    //
    // Two independent controllers exist (`readAloud` wraps AVSpeechSynthesizer, `httpReadAloud`
    // fetches audio from a configured HttpTTSEngine) rather than one shared abstraction -- see
    // `HttpReadAloudController`'s doc comment for why. `selectedHttpTTSEngineID` (empty = system
    // voice) picks which one is "active"; these helpers are the single place that branches on it,
    // so the rest of the view just calls e.g. `stopReadAloud()` without needing to know which
    // underlying controller is actually running.

    private var isUsingHttpTTS: Bool { !selectedHttpTTSEngineID.isEmpty }
    private var isReadAloudSpeaking: Bool { isUsingHttpTTS ? httpReadAloud.isSpeaking : readAloud.isSpeaking }
    private var isReadAloudPaused: Bool { isUsingHttpTTS ? httpReadAloud.isPaused : readAloud.isPaused }
    private var readAloudCurrentParagraphIndex: Int {
        isUsingHttpTTS ? httpReadAloud.currentParagraphIndex : readAloud.currentParagraphIndex
    }

    private func startOrStopReadAloud() {
        if isReadAloudSpeaking {
            stopReadAloud()
        } else {
            beginReadAloud(startIndex: currentReadingParagraphIndex)
        }
    }

    /// The first paragraph on screen -- 听 starts there, not at the top of the chapter.
    private var currentReadingParagraphIndex: Int {
        if !pageTurnStyle.isPaginated, let pageLayout, pageLayout.pages.indices.contains(currentPageIndexInChapter) {
            return pageLayout.visibleChunks(forPage: currentPageIndexInChapter).first?.paragraphIndex ?? 0
        }
        // 翻页 modes keep their own page; `PagedChapterReaderView` reports its first paragraph.
        return pageTurnStyle.isPaginated ? pagedFirstParagraphIndex : 0
    }

    /// The read-aloud player: what's happening, previous/next paragraph, pause/continue, sleep
    /// timer, and a clearly labelled 退出朗读. Shown whenever read-aloud is on, menu open or not.
    private var readAloudBar: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Label(isReadAloudPaused ? "已暂停" : "正在朗读", systemImage: isReadAloudPaused ? "pause.circle" : "waveform")
                    .font(.caption.weight(.semibold))
                Text("第 \(min(readAloudCurrentParagraphIndex + 1, max(paragraphs.count, 1)))/\(paragraphs.count) 段")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 4)
            Button {
                readAloudPreviousParagraph()
            } label: {
                Image(systemName: "backward.end.fill")
            }
            .accessibilityLabel("上一段")
            Button {
                toggleReadAloudPause()
            } label: {
                Image(systemName: isReadAloudPaused ? "play.fill" : "pause.fill")
                    .font(.title2)
            }
            .accessibilityLabel(isReadAloudPaused ? "继续" : "暂停")
            Button {
                readAloudNextParagraph()
            } label: {
                Image(systemName: "forward.end.fill")
            }
            .accessibilityLabel("下一段")
            Menu {
                if readAloudSleepTimerRemainingSeconds != nil {
                    Button("关闭定时", role: .destructive) { cancelReadAloudSleepTimer() }
                }
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) 分钟后暂停") { startReadAloudSleepTimer(minutes: minutes) }
                }
            } label: {
                if let remaining = readAloudSleepTimerRemainingSeconds {
                    Text(String(format: "%02d:%02d", remaining / 60, remaining % 60))
                        .font(.caption)
                        .monospacedDigit()
                } else {
                    Image(systemName: "moon.zzz")
                }
            }
            .accessibilityLabel("定时")
            Button {
                stopReadAloud()
            } label: {
                Label("退出", systemImage: "xmark")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.15), in: Capsule())
                    .foregroundStyle(.red)
            }
            .accessibilityLabel("退出朗读")
        }
        .font(.body)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
    }

    /// Shared by `startOrStopReadAloud` (always paragraph 0) and the long-press paragraph menu's
    /// "朗读，从这里开始" action (`chunk.paragraphIndex`) -- extracted so the engine-selection
    /// branching (system `AVSpeechSynthesizer` vs a configured `HttpTTSEngine`) only lives in one
    /// place.
    private func beginReadAloud(startIndex: Int) {
        if isUsingHttpTTS, let engine = httpTTSEngines.first(where: { $0.id == selectedHttpTTSEngineID }) {
            httpReadAloud.start(
                paragraphs: paragraphs, engine: engine, cache: env.httpTTSCache,
                bookTitle: bookTitle, chapterTitle: displayTitle(at: currentIndex), startIndex: startIndex
            )
        } else {
            readAloud.setRate(Float(readAloudRate))
            readAloud.start(paragraphs: paragraphs, bookTitle: bookTitle, chapterTitle: displayTitle(at: currentIndex), startIndex: startIndex)
        }
    }

    private func stopReadAloud() {
        readAloud.stop()
        httpReadAloud.stop()
    }

    /// Wired to `readAloud.onReachedEnd`/`httpReadAloud.onReachedEnd` in `.onAppear` -- fires when
    /// speech naturally runs out of the current chapter's paragraphs. Confirmed against Legado_Max's
    /// own `BaseReadAloudService.nextChapter()` that real read-aloud crosses chapter boundaries
    /// automatically instead of stopping at every one; without this, hands-free listening across a
    /// multi-chapter session meant manually restarting playback after every single chapter.
    ///
    /// Reuses `nextChapterPreview` exactly like `goToNextChapter`'s seamless path, but -- unlike that
    /// one -- doesn't require `pageLayout` to already be populated: starting the next chapter's
    /// speech only needs its raw purified `text` (which `loadNextChapterPreview` always fetches
    /// regardless of `pageTurnStyle`), not scroll-mode pagination, so this works the same way in
    /// paginated styles too. `isReadAloudAdvancing` (see its own doc comment) stops
    /// `.onChange(of: currentIndex)` from immediately undoing this by stopping the speech it just
    /// started.
    private func advanceReadAloudToNextChapter() {
        guard let preview = nextChapterPreview else {
            // Nothing prefetched yet -- either this is genuinely the last chapter, or prefetch
            // hasn't landed. Either way, the controller deliberately doesn't call `stop()` itself
            // once `onReachedEnd` is set (see its own doc comment), so this has to.
            stopReadAloud()
            return
        }
        isReadAloudAdvancing = true
        let wasUsingHttpTTS = isUsingHttpTTS
        let httpEngine = httpTTSEngines.first(where: { $0.id == selectedHttpTTSEngineID })
        commitToNextChapterPreview(preview, arrivingAtPageIndex: 0)
        let newParagraphs = preview.text.components(separatedBy: "\n")
        if wasUsingHttpTTS, let httpEngine {
            httpReadAloud.start(
                paragraphs: newParagraphs, engine: httpEngine, cache: env.httpTTSCache,
                bookTitle: bookTitle, chapterTitle: displayTitle(at: preview.index)
            )
        } else {
            readAloud.setRate(Float(readAloudRate))
            readAloud.start(paragraphs: newParagraphs, bookTitle: bookTitle, chapterTitle: displayTitle(at: preview.index))
        }
    }

    private func toggleReadAloudPause() {
        if isUsingHttpTTS { httpReadAloud.togglePause() } else { readAloud.togglePause() }
    }

    private func readAloudPreviousParagraph() {
        if isUsingHttpTTS { httpReadAloud.previousParagraph() } else { readAloud.previousParagraph() }
    }

    private func readAloudNextParagraph() {
        if isUsingHttpTTS { httpReadAloud.nextParagraph() } else { readAloud.nextParagraph() }
    }

    /// Real gap found comparing against Legado: read-aloud had no sleep timer at all (only the
    /// audiobook player did) -- `readAloud`/`httpReadAloud` both now implement the same
    /// `startSleepTimer`/`cancelSleepTimer` pair `AudiobookPlayerController` already had; these three
    /// just dispatch to whichever of the two is actually active, same pattern as
    /// `toggleReadAloudPause`/`readAloudPreviousParagraph`/`readAloudNextParagraph` above.
    private var readAloudSleepTimerRemainingSeconds: Int? {
        isUsingHttpTTS ? httpReadAloud.sleepTimerRemainingSeconds : readAloud.sleepTimerRemainingSeconds
    }

    private func startReadAloudSleepTimer(minutes: Int) {
        if isUsingHttpTTS { httpReadAloud.startSleepTimer(minutes: minutes) } else { readAloud.startSleepTimer(minutes: minutes) }
    }

    private func cancelReadAloudSleepTimer() {
        if isUsingHttpTTS { httpReadAloud.cancelSleepTimer() } else { readAloud.cancelSleepTimer() }
    }

    /// Icon-over-label button matching Legado's real bottom-most row style (`ll_catalog` etc. in
    /// `view_read_menu.xml` are icon+text, not bare icons) -- a plain icon-only button doesn't say
    /// what it does until you've already memorized it, which was part of what made the previous
    /// all-icon utility row hard to use at a glance.
    @ViewBuilder
    private func bottomFunctionButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.title3)
                Text(label)
                    .font(.caption2)
            }
            // Same "too small to tap" fix as the top bar -- the icon+label VStack's own natural
            // bounds were the entire touch target before this, well under a comfortable tap size.
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    /// Quick-access controls shown above the primary icon row when "设置" is tapped -- see the call
    /// site's doc comment for why this replaced opening `ReaderMoreSettingsSheet` directly. The 4
    /// shortcuts at the bottom route into whichever existing sheet/action already owns that setting
    /// rather than reimplementing it a second time inline (自动阅读 toggles the same auto-scroll/
    /// auto-page state the old overflow menu item did; 翻页动画 and 更多 just open `ReaderStyleSheet`
    /// /`ReaderMoreSettingsSheet` a click sooner than before).
    private func inlineSettingsPanel() -> some View {
        // Laid out like the reference app's 设置 panel: font size + 背景图片 + 字体 / theme
        // swatches + 更多主题 / spacing presets + 编辑主题 / 自动阅读 · 点击区域 · 翻页方式 · 更多.
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                panelPill("A-") { fontSize = max(12, fontSize - 1) }
                Text("\(Int(fontSize))")
                    .font(.subheadline)
                    .monospacedDigit()
                    .frame(minWidth: 28)
                panelPill("A+") { fontSize = min(36, fontSize + 1) }
                Spacer(minLength: 4)
                PhotosPicker(selection: $backgroundPickerItem, matching: .images) {
                    panelPillLabel("背景图片", highlighted: backgroundImageStamp > 0)
                }
                if backgroundImageStamp > 0 {
                    Button {
                        ReaderBackgroundImage.clear()
                        backgroundImageStamp = 0
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("移除背景图片")
                }
                Menu {
                    Picker("字体", selection: $fontName) {
                        ForEach(ReaderFontOption.allCases) { option in
                            Text(option.displayName).tag(option.rawValue)
                        }
                        ForEach(customFontFamilies, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                    Divider()
                    Button("导入字体…", systemImage: "square.and.arrow.down") { isImportingFont = true }
                    if customFontFamilies.contains(fontName) {
                        Button("删除当前字体", systemImage: "trash", role: .destructive) {
                            ReaderCustomFonts.remove(family: fontName)
                            fontName = ""
                            customFontFamilies = ReaderCustomFonts.families()
                        }
                    }
                } label: {
                    panelPillLabel(ReaderFontOption.displayName(for: fontName), highlighted: !fontName.isEmpty)
                }
            }

            HStack(spacing: 10) {
                ThemeSwatchPicker(theme: $theme)
                panelPill("更多主题") { isShowingStyleSheet = true }
            }

            HStack(spacing: 10) {
                ForEach(ReaderSpacingPreset.allCases) { preset in
                    spacingPresetButton(preset)
                }
                Spacer(minLength: 4)
                panelPill("编辑主题") { isShowingStyleSheet = true }
            }

            Divider()

            HStack {
                settingsQuickLink(icon: pageTurnStyle.isPaginated ? (isAutoPaging ? "pause.circle" : "play.circle") : (isAutoScrolling ? "pause.circle" : "play.circle"), label: "自动阅读") {
                    if pageTurnStyle.isPaginated {
                        toggleAutoPage()
                    } else {
                        toggleAutoScroll()
                    }
                }
                Spacer()
                settingsQuickLink(icon: "square.grid.3x3", label: "点击区域") {
                    isShowingTapZoneConfig = true
                }
                Spacer()
                // The reference's third shortcut shows (and switches) the current page-turn mode
                // directly -- 「滚动翻页 ▸」 -- instead of opening a whole sheet for it.
                Menu {
                    Picker("翻页方式", selection: $pageTurnStyle) {
                        ForEach(PageTurnStyle.allCases) { style in
                            Text(style.displayName + "翻页").tag(style)
                        }
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "rectangle.on.rectangle").font(.body)
                        Text(pageTurnStyle.displayName + "翻页").font(.caption2)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                Spacer()
                settingsQuickLink(icon: "ellipsis", label: "更多") {
                    isShowingMoreSettings = true
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.bar)
        .onAppear { customFontFamilies = ReaderCustomFonts.families() }
        .fileImporter(isPresented: $isImportingFont, allowedContentTypes: [.font]) { result in
            switch result {
            case .success(let url):
                do {
                    let family = try ReaderCustomFonts.importFont(from: url)
                    customFontFamilies = ReaderCustomFonts.families()
                    fontName = family
                    fontActivation += 1
                    showToast("已导入字体：\(family)")
                } catch {
                    showToast(error.localizedDescription)
                }
            case .failure(let error):
                showToast(error.localizedDescription)
            }
        }
        .onChange(of: backgroundPickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let stamp = ReaderBackgroundImage.save(data) {
                    backgroundImageStamp = stamp
                }
                backgroundPickerItem = nil
            }
        }
    }

    private func panelPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            panelPillLabel(title, highlighted: false)
        }
        .buttonStyle(.plain)
    }

    private func panelPillLabel(_ title: String, highlighted: Bool) -> some View {
        Text(title)
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                highlighted ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                in: Capsule()
            )
            .foregroundStyle(highlighted ? Color.accentColor : Color.primary)
    }

    /// One of the four spacing presets, drawn as a little stack of lines like the reference.
    private func spacingPresetButton(_ preset: ReaderSpacingPreset) -> some View {
        let isSelected = lineSpacing == preset.lineSpacing && paragraphSpacing == preset.paragraphSpacing
        return Button {
            lineSpacing = preset.lineSpacing
            paragraphSpacing = preset.paragraphSpacing
        } label: {
            VStack(spacing: preset.gap) {
                ForEach(0..<preset.lineCount, id: \.self) { _ in
                    Capsule().frame(width: 18, height: 1.5)
                }
            }
            .frame(width: 52, height: 34)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2))
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(["紧凑", "标准", "宽松", "很宽松"][ReaderSpacingPreset.allCases.firstIndex(of: preset) ?? 0])
    }

    @ViewBuilder
    private func settingsQuickLink(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.body)
                Text(label).font(.caption2)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    /// Resolves a raw tap location to one of the 3x3 zones and runs whatever action the user has
    /// configured for it (default: side columns turn chapters, middle column toggles chrome --
    /// see `ReaderTapZoneGrid.standard`). Zones are measured against the screen bounds rather than
    /// a `GeometryReader`-measured local size, matching the same approximation already used for the
    /// scroll content's own sizing a few lines up in `body`.
    private func handleTap(at location: CGPoint) {
        noteReadingActivity()
        if openTappedImage(at: location) { return }
        let screenSize = UIScreen.main.bounds.size
        let col = min(2, max(0, Int(location.x / (screenSize.width / 3))))
        let row = min(2, max(0, Int(location.y / (screenSize.height / 3))))
        perform(ReaderTapZoneGrid.decode(tapZoneGridRaw).action(row: row, col: col))
    }

    /// 翻页 modes' tap zones: page turns are handed back to the paged view (it owns the page and
    /// its animation), everything else is done here.
    private func resolvePagedTap(at location: CGPoint) -> PagedTapResult {
        noteReadingActivity()
        if openTappedImage(at: location) { return .handled }
        let screen = UIScreen.main.bounds.size
        let zone = ReaderTapZoneGrid.zone(x: location.x, y: location.y, width: screen.width, height: screen.height)
        let action = ReaderTapZoneGrid.decode(pagedTapZoneGridRaw, fallback: .pagedStandard).action(row: zone.row, col: zone.col)
        switch action {
        case .nextPage: return .nextPage
        case .previousPage: return .previousPage
        default:
            perform(action)
            return .handled
        }
    }

    /// 阅读时长 counts while the reader is actually being used, in the foreground (read-aloud in
    /// the background isn't counted).
    private func noteReadingActivity() {
        guard scenePhase == .active else { return }
        readingTime.activity()
    }

    /// A tap on a 正文插图 opens it full screen (like Legado) -- only while the menu is hidden; with
    /// the menu up, a tap keeps doing what the tap zones say (usually: hide the menu).
    private func openTappedImage(at location: CGPoint) -> Bool {
        guard !isChromeVisible, let address = imageHits.address(at: location) else { return false }
        viewedImage = ViewedChapterImage(address: address)
        return true
    }

    private func perform(_ action: ReaderTapZoneAction) {
        switch action {
        case .none:
            break
        case .toggleChrome:
            isChromeVisible.toggle()
        case .previousChapter:
            goToPreviousChapter()
        case .nextChapter:
            goToNextChapter()
        case .openToc:
            isShowingToc = true
        case .nextPage:
            animatedPageStep(direction: 1)
        case .previousPage:
            animatedPageStep(direction: -1)
        case .exitReader:
            requestExit()
        case .readAloudPreviousParagraph:
            readAloudPreviousParagraph()
        case .readAloudNextParagraph:
            readAloudNextParagraph()
        case .toggleReadAloudPauseResume:
            toggleReadAloudPause()
        case .toggleBookmark:
            Task { await toggleBookmark() }
        case .editContent:
            isShowingContentEdit = true
        case .togglePurification:
            isShowingReplaceRules = true
        case .contentSearch:
            paragraphMenuText = ""
            isShowingContentSearch = true
        }
    }

    /// Real usage feedback: tapping 目录 while the 设置 panel was open slid the table of contents
    /// in on top of the still-open settings. Close the menu (and its panels) first, then show it.
    private var floatingActionsRow: some View {
        HStack(spacing: 8) {
            floatingPill("刷新", icon: "arrow.clockwise") { refreshChapter() }
            floatingPill("换源", icon: "arrow.triangle.2.circlepath") { isShowingChangeSource = true }
            Menu {
                Button("缓存后面 50 章") { cacheAhead(count: 50) }
                Button("缓存后面全部章节") { cacheAhead(count: nil) }
                Button("缓存全本") { cacheAhead(count: nil, fromStart: true) }
                if cacheTask != nil && cacheProgressText != nil {
                    Button("停止缓存", role: .destructive) {
                        cacheTask?.cancel()
                        cacheProgressText = nil
                    }
                }
            } label: {
                floatingPillLabel(cacheProgressText ?? "缓存", icon: "icloud.and.arrow.down")
            }
            Button {
                startOrStopReadAloud()
            } label: {
                Image(systemName: "headphones")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Color.accentColor, in: Circle())
                    .shadow(radius: 3, y: 1)
            }
            .accessibilityLabel("听书")
        }
    }

    private func floatingPill(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            floatingPillLabel(title, icon: icon)
        }
        .buttonStyle(.plain)
    }

    private func floatingPillLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.caption)
            Text(title).font(.caption).lineLimit(1).monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
        .foregroundStyle(.primary)
    }

    /// The current chapter's own web address (Legado URL options after "," stripped), resolved
    /// against the book page for relative links.
    private var chapterWebURL: URL? {
        let raw = chapter.url.components(separatedBy: ",{").first ?? chapter.url
        guard !raw.isEmpty, !raw.hasPrefix("javascript:") else { return nil }
        guard let url = URL(string: raw, relativeTo: URL(string: bookUrl))?.absoluteURL,
              url.scheme == "http" || url.scheme == "https" else { return nil }
        return url
    }

    /// 刷新: throw away this chapter's cached copy and fetch it again.
    private func refreshChapter() {
        Task {
            try? await env.chapterCacheStore.removeChapter(bookUrl: bookUrl, index: chapter.index)
            justCommittedFromPreview = false
            await load()
        }
    }

    /// 缓存: download chapters ahead (or the whole book) into the offline cache, a few at a time,
    /// with the count shown on the pill.
    private func cacheAhead(count: Int?, fromStart: Bool = false) {
        cacheTask?.cancel()
        let start = fromStart ? 0 : currentIndex + 1
        let end = count.map { min(start + $0, chapters.count) } ?? chapters.count
        guard start < end else {
            showToast("后面没有章节了")
            return
        }
        let targets = Array(chapters[start..<end])
        let bookUrl = bookUrl
        let source = source
        let httpClient = env.httpClient
        let cacheStore = env.chapterCacheStore
        let allChapters = chapters
        cacheTask = Task {
            let cached = (try? await cacheStore.downloadedIndices(bookUrl: bookUrl)) ?? []
            let remaining = targets.filter { !cached.contains($0.index) }
            var done = targets.count - remaining.count
            cacheProgressText = "\(done)/\(targets.count)"
            var offset = 0
            while offset < remaining.count, !Task.isCancelled {
                let batch = Array(remaining[offset..<min(offset + 4, remaining.count)])
                await withTaskGroup(of: Void.self) { group in
                    for item in batch {
                        group.addTask {
                            let position = allChapters.firstIndex { $0.index == item.index }
                            let next = position.flatMap { allChapters.indices.contains($0 + 1) ? allChapters[$0 + 1].url : nil }
                            if let content = try? await ContentService.fetchContent(
                                source: source, chapter: item, httpClient: httpClient, nextChapterUrl: next
                            ) {
                                try? await cacheStore.save(bookUrl: bookUrl, index: item.index, content: content)
                            }
                        }
                    }
                }
                offset += batch.count
                done += batch.count
                cacheProgressText = "\(done)/\(targets.count)"
            }
            cacheProgressText = nil
            if !Task.isCancelled { showToast("已缓存 \(targets.count) 章") }
        }
    }

    private func showToast(_ message: String) {
        withAnimation { readerToast = message }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation { if readerToast == message { readerToast = nil } }
        }
    }

    private func openTextSelection(for chunk: ChapterPageLayout.Chunk, isCurrentChapter: Bool) {
        guard isCurrentChapter, paragraphs.indices.contains(chunk.paragraphIndex) else {
            // A neighbouring chapter's preview: just that paragraph.
            textSelection = TextSelectionContext(
                title: "选择文字", text: chunk.text,
                selection: NSRange(location: 0, length: (chunk.text as NSString).length), paragraphIndex: nil
            )
            return
        }
        var start = 0
        for paragraph in paragraphs.prefix(chunk.paragraphIndex) {
            start += (paragraph as NSString).length + 1
        }
        let length = (paragraphs[chunk.paragraphIndex] as NSString).length
        textSelection = TextSelectionContext(
            title: chapter.title, text: text, selection: NSRange(location: start, length: length),
            paragraphIndex: chunk.paragraphIndex
        )
    }

    private func runPendingSelectionAction() {
        guard let pending = pendingSelectionAction else { return }
        pendingSelectionAction = nil
        let (action, selected, range, paragraphIndex) = pending
        paragraphMenuText = selected
        switch action {
        case .purify: isShowingReplaceRuleSeed = true
        case .search: isShowingContentSearch = true
        case .dictionary: isShowingDictLookup = true
        case .webSearch: isShowingWebSearch = true
        case .readAloud:
            let start = paragraphs.firstIndex { $0.contains(selected) } ?? paragraphIndex ?? 0
            beginReadAloud(startIndex: start)
        case .annotate(let style, let color):
            addAnnotation(range: range, style: style, color: color, openEditor: false)
        case .note:
            addAnnotation(range: range, style: .highlight, color: .yellow, openEditor: true)
        }
    }

    private func hidePagedBookInfo() {
        withAnimation(.easeInOut(duration: 0.25)) { isShowingPagedBookInfo = false }
    }

    /// Back button / 退出阅读 tap zone: a book that isn't on the shelf asks whether to shelve it
    /// first (Legado's 放入书架 prompt) -- otherwise the reading position would just be lost.
    private func requestExit() {
        if promptAddToShelfOnExit && !isBookInShelf {
            isShowingAddToShelfPrompt = true
        } else {
            dismiss()
        }
    }

    /// Shelves the book at the current reading position.
    private func addCurrentBookToShelf() async {
        let offset: Int = {
            guard !pageTurnStyle.isPaginated, let pageLayout,
                  pageLayout.pages.indices.contains(currentPageIndexInChapter) else { return 0 }
            return pageLayout.pages[currentPageIndexInChapter].location
        }()
        let book = ShelfBook.fromReader(
            bookSourceUrl: source.bookSourceUrl, bookUrl: bookUrl, tocUrl: tocUrl, name: bookTitle,
            author: bookAuthor ?? bookInfoForCover?.author, coverUrl: bookInfoForCover?.coverUrl,
            intro: bookInfoForCover?.intro, chapterTitles: chapters.map(\.title),
            currentChapterIndex: currentIndex, characterOffset: offset
        )
        try? await env.shelfStore.addOrUpdate(book)
        isBookInShelf = true
    }

    /// The title shown for the chapter at this position (see `displayTitles`).
    private func displayTitle(at index: Int) -> String {
        if displayTitles.indices.contains(index), displayTitles.count == chapters.count { return displayTitles[index] }
        return chapters.indices.contains(index) ? chapters[index].title : ""
    }

    /// Runs the whole TOC through the 作用于标题 rules (once per chapter load; a no-op when no
    /// title rule applies to this book).
    private func refreshDisplayTitles(rules: [ReplaceRule]) async {
        let titles = chapters.map(\.title)
        let bookName = bookTitle
        let sourceUrl = source.bookSourceUrl
        displayTitles = await Task.detached(priority: .userInitiated) {
            ReplaceRuleApplier.displayTitles(rules, titles: titles, bookName: bookName, sourceUrl: sourceUrl)
        }.value
    }

    /// What the 页眉 / 页脚 slots show right now.
    private func tipContext(now: Date) -> ReaderTipContext {
        var page: Int?
        var pageCount: Int?
        if pageTurnStyle.isPaginated, let pagedPageProgress {
            page = pagedPageProgress.current
            pageCount = pagedPageProgress.total
        } else if let pageLayout, !pageLayout.pages.isEmpty {
            page = currentPageIndexInChapter + 1
            pageCount = pageLayout.pages.count
        }
        let level = UIDevice.current.batteryLevel
        return ReaderTipContext(
            chapterTitle: displayTitle(at: currentIndex), bookTitle: bookTitle, page: page, pageCount: pageCount,
            chapterNumber: currentIndex + 1, chapterCount: chapters.count, progressText: wholeBookProgressText,
            now: now, batteryLevel: level < 0 ? nil : Double(level)
        )
    }

    /// Which paragraph of the current chapter contains this character offset.
    private func paragraphIndex(atCharacterOffset offset: Int) -> Int {
        var running = 0
        for (index, paragraph) in paragraphs.enumerated() {
            running += (paragraph as NSString).length + 1
            if running > offset { return index }
        }
        return 0
    }

    private func openTocClosingMenus() {
        isSettingsPanelVisible = false
        isBrightnessVisible = false
        isChromeVisible = false
        isShowingToc = true
    }

    private func toggleAutoScroll() {
        if isAutoScrolling {
            stopAutoScroll()
        } else {
            startAutoScroll()
        }
    }

    /// Advances one real page per `autoScrollInterval` seconds, hands-free, via the same animated
    /// slide `animatedPageStep` gives a volume-key/tap-zone turn -- this used to be a paragraph-step
    /// approximation scrolling to a raw (and, after the page-based rewrite, nonexistent) `Int`
    /// content id, silently a no-op; real page tracking now makes a real per-page auto-advance
    /// possible instead. Crosses chapter boundaries automatically (via `animatedPageStep` →
    /// `commitPageOffset` → `stepToNextPage`'s own existing chapter-crossing) and only stops at the
    /// genuine end of the book -- confirmed against Legado_Max's own `AutoPager`/`TextPageFactory.
    /// moveToNext` that real hands-free auto-reading runs unattended straight through chapter
    /// boundaries, not just within one chapter. This reader used to deliberately stop at each
    /// chapter's own last page instead, over-cautiously conflating "don't skip the user past a
    /// boundary mid-drag" (a real concern for the *live-drag* crossing machinery, which is driven by
    /// the user's own finger) with auto-reading, which has no such risk -- there's no finger to skip
    /// out from under.
    private func startAutoScroll() {
        autoScrollTask?.cancel()
        isAutoScrolling = true
        autoScrollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(autoScrollInterval, 0.5) * 1_000_000_000))
                guard !Task.isCancelled else { break }
                guard canAutoAdvanceFurther() else { break }
                animatedPageStep(direction: 1)
            }
            if !Task.isCancelled {
                isAutoScrolling = false
            }
        }
    }

    /// Whether there's anywhere further for `startAutoScroll` to advance to -- another page left in
    /// the current chapter, or a next chapter already prefetched and paginated and ready to cross
    /// into (mirrors `stepToNextPage`'s own two-branch check, without actually committing the step).
    /// `false` genuinely means "the end of the book" *or* "the next chapter hasn't finished
    /// prefetching yet" -- the latter is rare in practice (auto-scroll's multi-second interval gives
    /// `prefetchUpcomingChapters`/`loadNextChapterPreview` ample time to land between steps) and just
    /// means auto-scroll pauses at that chapter's last page rather than getting stuck retrying.
    private func canAutoAdvanceFurther() -> Bool {
        if let pageLayout, currentPageIndexInChapter < pageLayout.pages.count - 1 { return true }
        return nextChapterPreview?.pageLayout != nil
    }

    private func stopAutoScroll() {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        isAutoScrolling = false
    }

    /// Paginated-mode equivalent of auto-scroll -- Legado's real "自动翻页" (`AutoPager`) works this
    /// way regardless of page-turn style since its reader is always page-based; this reader only
    /// has a real page concept in the 4 non-`.scroll` styles, so this is the paginated-only half of
    /// the same "hands-free reading" feature, reusing the same `autoScrollInterval` setting and the
    /// `pageTurnRequest` channel volume keys already drive.
    private func toggleAutoPage() {
        if isAutoPaging {
            stopAutoPage()
        } else {
            startAutoPage()
        }
    }

    private func startAutoPage() {
        autoPageTask?.cancel()
        isAutoPaging = true
        autoPageTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(autoScrollInterval, 0.5) * 1_000_000_000))
                guard !Task.isCancelled else { break }
                pageTurnRequest = .next
            }
        }
    }

    private func stopAutoPage() {
        autoPageTask?.cancel()
        autoPageTask = nil
        isAutoPaging = false
    }

    private func applyChineseConversion(_ text: String) -> String {
        switch chineseConversion {
        case .off: return text
        case .toTraditional: return ChineseTextConverter.convert(text, direction: .simplifiedToTraditional)
        case .toSimplified: return ChineseTextConverter.convert(text, direction: .traditionalToSimplified)
        }
    }

    /// Feeds `ChapterContentSearchView` -- only chapters already saved to `chapterCacheStore` (via
    /// the "缓存全本"/per-chapter caching flow) are searchable, since fetching every remaining
    /// chapter over the network on-demand just to search it would be slow and wasteful.
    private func loadCachedChaptersForSearch() async -> [(index: Int, title: String, text: String)] {
        var result: [(index: Int, title: String, text: String)] = []
        for chapter in chapters {
            if let cached = try? await env.chapterCacheStore.chapter(bookUrl: bookUrl, index: chapter.index) {
                result.append((index: chapter.index, title: chapter.title, text: cached.text))
            }
        }
        return result
    }

    /// Adopts a different source for the book currently being read, in place -- fetches the new
    /// source's own table of contents, carries the chapter *index* over as a best-effort
    /// approximation (same convention `ShelfView.switchSource` already uses: chapter numbering is
    /// usually close enough across sources for the same book, clamped if the new list is shorter),
    /// and updates the shelf entry too if this book happens to be shelved -- reading a book doesn't
    /// require it to be on the shelf (e.g. reached via "立即阅读" from the detail page), so that part
    /// is skipped when there's nothing to update.
    private func switchSource(to newSource: BookSource, match: SearchResult) async {
        let oldBookUrl = bookUrl
        let bookInfo = try? await BookInfoService.fetchBookInfo(source: newSource, bookURL: match.bookUrl, httpClient: env.httpClient)
        guard let tocUrl = bookInfo?.tocUrl else { return }
        let newChapters = (try? await TocService.fetchChapterList(source: newSource, tocURL: tocUrl, httpClient: env.httpClient)) ?? []
        guard !newChapters.isEmpty else { return }

        let newIndex = min(currentIndex, newChapters.count - 1)
        source = newSource
        bookUrl = match.bookUrl
        self.tocUrl = tocUrl
        chapters = newChapters
        bookTitle = bookInfo?.name ?? match.name
        currentIndex = newIndex

        if let existing = try? await env.shelfStore.book(bookUrl: oldBookUrl) {
            let updated = ShelfBook(
                bookSourceUrl: newSource.bookSourceUrl,
                bookUrl: match.bookUrl,
                name: bookInfo?.name ?? match.name,
                author: bookInfo?.author ?? match.author,
                coverUrl: bookInfo?.coverUrl ?? match.coverUrl,
                intro: bookInfo?.intro ?? match.intro,
                tocUrl: tocUrl,
                lastChapterTitle: bookInfo?.lastChapter ?? match.lastChapter,
                addedAt: existing.addedAt,
                groups: existing.groups,
                lastReadChapterIndex: newIndex,
                lastReadChapterTitle: newChapters[newIndex].title,
                lastReadCharacterOffset: 0,
                lastReadAt: existing.lastReadAt,
                totalChapterCount: newChapters.count,
                customName: existing.customName, customAuthor: existing.customAuthor, customIntro: existing.customIntro,
                pinnedAt: existing.pinnedAt, latestChapterAt: existing.latestChapterAt, order: existing.order
            )
            try? await env.shelfStore.remove(bookUrl: oldBookUrl)
            try? await env.shelfStore.addOrUpdate(updated)
        }
    }

    /// Fixes just the chapter currently on screen without switching the book's source for anything
    /// else -- fetches the alternate source's real table of contents, auto-matches this chapter's
    /// title within it (falling back to the same index if no title matches) purely to pre-highlight
    /// a sensible default, then hands off to `ChapterSourcePickerView` for the user to confirm or pick
    /// a different chapter themselves. Real gap found comparing against Legado's own
    /// `ChangeChapterSourceDialog`: this used to auto-commit the matched chapter with no way to see
    /// the real TOC or override a wrong guess (different chapter splitting/numbering between sources
    /// is common enough that a title match can legitimately land on the wrong chapter).
    private func switchChapterSource(to newSource: BookSource, match: SearchResult) async {
        let originalIndex = chapter.index
        let originalTitle = chapter.title
        isLoading = true
        do {
            let bookInfo = try await BookInfoService.fetchBookInfo(source: newSource, bookURL: match.bookUrl, httpClient: env.httpClient)
            let altChapters = try await TocService.fetchChapterList(source: newSource, tocURL: bookInfo.tocUrl, httpClient: env.httpClient)
            guard !altChapters.isEmpty else {
                errorMessage = "对方书源没有可用章节"
                isLoading = false
                return
            }
            let byTitle = altChapters.first(where: { $0.title == originalTitle })
            let fallback: BookChapter? = altChapters.indices.contains(originalIndex) ? altChapters[originalIndex] : altChapters.first
            chapterSourcePicker = ChapterSourcePickerContext(
                source: newSource, chapters: altChapters, highlightedIndex: (byTitle ?? fallback)?.index,
                originalIndex: originalIndex
            )
        } catch {
            errorMessage = "本章换源失败: \(error)"
        }
        isLoading = false
    }

    /// The tail half of the old `switchChapterSource` -- fetches the user's actually-chosen chapter's
    /// content and saves it into `chapterCacheStore` under the *original* book/index. `load()`'s
    /// existing cache-first lookup then picks it up transparently, exactly as if the chapter had been
    /// downloaded normally, so the fix persists across relaunches without any new loading path.
    private func commitChapterSourcePick(source: BookSource, chapters: [BookChapter], originalIndex: Int, chosen: BookChapter) async {
        do {
            let content = try await ContentService.fetchContent(
                source: source, chapter: chosen, httpClient: env.httpClient,
                nextChapterUrl: chapters.indices.contains(chosen.index + 1) ? chapters[chosen.index + 1].url : nil
            )
            try await env.chapterCacheStore.save(bookUrl: bookUrl, index: originalIndex, content: content)
        } catch {
            errorMessage = "本章换源失败: \(error)"
            return
        }
        await load()
    }

    /// Builds one paragraph's flowing text as a concatenation of styled `Text` runs -- SwiftUI's
    /// `Text + Text` only carries text-level attributes (color/weight/etc.) across the join, not
    /// view-level ones like `.background()`, so highlighted spans are set apart with color+bold
    /// rather than a literal background tint.
    private func highlightedText(_ paragraph: String) -> Text {
        let segments = HighlightRuleApplier.segments(highlightRules, in: paragraph)
        return segments.reduce(Text("")) { partial, segment in
            if let rule = segment.rule {
                return partial + Text.highlighted(segment.text, rule: rule)
            } else {
                return partial + Text(segment.text).foregroundStyle(theme.textColor(for: colorScheme, customText: Color(hex: customThemeTextHex)))
            }
        }
    }

    /// One paragraph through `ReaderParagraphText` (highlight rules, 首行缩进, 字距, 字重,
    /// 两端对齐) -- or, for an image line, the picture at the height pagination reserved for it.
    @ViewBuilder
    private func paragraphView(_ paragraph: String, indented: Bool, marks: [AnnotationMark] = []) -> some View {
        if let address = ChapterImage.url(in: paragraph) {
            ChapterImageView(
                address: address,
                height: CGFloat(ChapterImage.displayHeight(
                    width: Double(scrollPageSize.width), pageHeight: Double(scrollPageSize.height)
                )),
                source: source, referer: chapter.url, hits: imageHits
            )
        } else {
            // Indented paragraphs lose their own leading blanks; the 划线 runs move with the text.
            let shown = indented ? String(paragraph.drop(while: \.isWhitespace)) : paragraph
            let dropped = (paragraph as NSString).length - (shown as NSString).length
            ReaderParagraphText(
                prefix: indented && paragraphIndent > 0 ? String(repeating: "　", count: paragraphIndent) : "",
                segments: HighlightRuleApplier.segments(highlightRules, in: shown),
                font: ReaderFontOption.uiFont(fontName, size: fontSize, weight: ReaderTextWeight(stored: fontWeightRaw)),
                color: theme.textColor(for: colorScheme, customText: Color(hex: customThemeTextHex)),
                lineSpacing: lineSpacing, kerning: CGFloat(ReaderLetterSpacing.clamped(letterSpacing)), justified: justifyText,
                marks: marks.compactMap { $0.droppingLeading(dropped) }
            )
        }
    }

    /// Prepends `paragraphIndent` full-width spaces before running the paragraph through
    /// `highlightedText` -- real usage feedback wanted every paragraph's first line indented like
    /// real Chinese print typesetting, not just the ones lucky enough to come from a book source
    /// whose own `replaceRegex` happened to add it (see `ReaderSettingsKey.paragraphIndent`'s doc
    /// comment). Prepending before highlighting is safe: the indent is plain, unstyled leading
    /// whitespace, so it can't shift where a highlight rule's own match offsets land in the rest of
    /// the (unindented) source text used to compute `segments`.
    ///
    /// Strips the paragraph's own leading whitespace first -- real usage feedback (a second round,
    /// after this Stepper already existed): dragging it down still left an oddly-large indent for
    /// books from a source whose `ruleContent.replaceRegex` *also* adds its own leading full-width
    /// spaces (`ContentService.applyReplaceRegex` -- a real, common, still-supported convention, not
    /// a bug there), stacking with this setting's own instead of replacing it. Stripping first makes
    /// this Stepper the *one* true source of the visible indent amount regardless of what a source
    /// already baked in, rather than only ever being able to add on top of an unknown amount. Purely
    /// a rendering-time normalization -- the underlying `text`/`paragraphs`/`ChapterPageLayout`
    /// character offsets that bookmarks/read-aloud/highlighting all key off of are untouched, so nothing
    /// downstream of pagination needs to change to stay consistent with this.
    private func indentedText(_ paragraph: String) -> Text {
        let normalized = String(paragraph.drop(while: \.isWhitespace))
        guard paragraphIndent > 0 else { return highlightedText(normalized) }
        return Text(String(repeating: "　", count: paragraphIndent)) + highlightedText(normalized)
    }

    /// Bold, centered chapter title shown inline in the reading area itself -- real usage feedback,
    /// with a reference screenshot, wanted this for *every* chapter section (including the very
    /// first/current one, which previously relied on the top bar alone) and wanted the gap before it
    /// to read as genuine blank space, not a drawn rule -- a plain `Divider()` line was tried first
    /// and reads as "a UI element," not "empty space between chapters," so this is just padding.
    private func chapterHeading(_ title: String) -> some View {
        highlightedTitleText(title)
            .font(.title3.bold())
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 36)
            .padding(.bottom, 12)
            .padding(.horizontal, 4)
    }

    /// Same `HighlightRuleApplier` pipeline `highlightedText` runs body paragraphs through, just with
    /// `isTitle: true` -- previously this heading never ran highlight rules at all, so a rule scoped
    /// to "仅标题" had nowhere in the reading UI it could ever actually show up.
    private func highlightedTitleText(_ title: String) -> Text {
        let segments = HighlightRuleApplier.segments(highlightRules, in: title, isTitle: true)
        return segments.reduce(Text("")) { partial, segment in
            if let rule = segment.rule {
                return partial + Text.highlighted(segment.text, rule: rule)
            } else {
                return partial + Text(segment.text).foregroundStyle(theme.textColor(for: colorScheme, customText: Color(hex: customThemeTextHex)))
            }
        }
    }

    /// Real, screen-measured `.scroll` mode rendering, built directly on Legado_Max's own real
    /// mechanism instead of a native `ScrollView` -- confirmed against `ContentTextView`/
    /// `ScrollPageDelegate`/`ReadBook` that Legado's continuous-scroll mode isn't a system scroll
    /// container at all: it composites up to 3 screen-sized `TextPage`s at fixed vertical offsets
    /// from a single pixel value it tracks itself (`pageOffset`), moved directly by raw touch
    /// deltas, and steps `durPageIndex`/`durChapterIndex` by exactly one page/chapter the instant
    /// that offset would exceed one page's height -- there's no separate "detect where the scroll
    /// ended up and decide what that means" step at all. This reader's own `.scroll` mode used to be
    /// a native `ScrollView` plus a SwiftUI preference-key position *detector*; repeated real-device
    /// testing found that "detect after the fact" approach fundamentally racy (chapters failing to
    /// connect, backward-cascade jumps that kept finding new gaps to slip through even after several
    /// rounds of fixes targeting each one) in a way this direct port isn't, because there's no
    /// detection step left to race against -- `dragOffset`/`commitPageOffset` (see their own doc
    /// comments) *are* the state, exactly the way Legado's `pageOffset`/`ContentTextView.scroll` are.
    @ViewBuilder
    private func scrollModeBody() -> some View {
        GeometryReader { geo in
            let contentSize = CGSize(
                width: max(geo.size.width - pageMarginLeading - pageMarginTrailing, 0),
                height: max(geo.size.height - pageMarginTop - pageMarginBottom, 0)
            )
            // Up to 3 stacked slots (previous page / current page / next page, each exactly one
            // screen tall) positioned purely by `dragOffset` -- mirrors Legado_Max's own
            // `ContentTextView.drawPage` compositing up to 3 `TextPage`s at once. The slots are
            // built here (only when this body re-runs, i.e. when the current page changes) and the
            // per-frame offset is applied inside `ScrollPageStack`, which is the only view that
            // reads it -- so dragging and flinging never rebuild page text.
            ScrollPageStack(
                state: scrollOffsetState,
                fallbackHeight: contentSize.height,
                slots: scrollSlots(size: contentSize)
            )
            .frame(width: contentSize.width, height: contentSize.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .padding(EdgeInsets(top: pageMarginTop, leading: pageMarginLeading, bottom: pageMarginBottom, trailing: pageMarginTrailing))
            // `minimumDistance: 0` (fires from touch-down, not after some slop) plus `coordinateSpace:
            // .global` (so `handleTap`'s screen-bounds zone math keeps working unchanged) -- the same
            // tap-vs-scroll disambiguation this reader already used before this rewrite (`hypot
            // (translation) <= touchSlop` in `.onEnded` below), just now the *only* gesture on this
            // content instead of a `.simultaneousGesture` running alongside a `ScrollView`'s own
            // competing pan recognizer, since there's no `ScrollView` here anymore to compete with.
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        // `value.translation` resets to zero at the start of every new gesture, but
                        // `dragOffset` is meant to persist across separate drags (see its own doc
                        // comment) -- capturing what it already rested at the instant a fresh gesture
                        // begins (its translation is exactly `.zero` on that very first callback,
                        // since `minimumDistance: 0` means this fires immediately on touch-down) is
                        // what lets each subsequent callback add on top of that instead of overwriting
                        // it. A fresh touch-down also grabs control away from any still-settling fling
                        // or animated page-turn from a moment ago, matching how grabbing a real
                        // decelerating scroll view stops it dead rather than fighting your finger.
                        if value.translation == .zero {
                            flingDriver.stop()
                            pendingPageStepTask?.cancel()
                            pendingPageStepTask = nil
                            dragGestureBaseOffset = dragOffset
                        }
                        commitPageOffset(dragGestureBaseOffset + value.translation.height)
                    }
                    .onEnded { value in
                        if hypot(value.translation.width, value.translation.height) <= touchSlop {
                            handleTap(at: value.location)
                            return
                        }
                        // Fling with the release velocity -- Legado_Max's `ScrollPageDelegate.
                        // onAnimStart` hands it to a `Scroller`; this runs the same exponential
                        // deceleration UIScrollView uses, frame by frame (see `startFling`).
                        startFling(velocity: value.velocity.height)
                    }
            )
            .task(id: scrollPaginationKey(size: contentSize)) {
                await repaginateForScroll(size: contentSize)
            }
        }
    }

    /// One page's worth of content, sized to fill exactly one screen -- the unit `scrollModeBody`
    /// stacks 3 of at fixed offsets. `resolvedPage(relativeIndex:)` does the actual cross-chapter
    /// lookup; this just turns the result into a view, rendering nothing (not crashing) when that
    /// page doesn't exist yet -- very start/end of the whole book, or a neighboring chapter's
    /// preview genuinely hasn't finished loading. `commitPageOffset` already refuses to scroll past
    /// that boundary, so an empty slot here is only ever visible for a fraction of a drag before it
    /// clamps, not something a user can actually linger on.
    /// Contiguous run of slots around the current page: up to 2 before it (an animated backward
    /// turn slides a whole screen) and up to 4 after it (a chapter's last page can be only a line
    /// or two, so several short slots may be needed to fill the screen below a long one).
    private func scrollSlots(size: CGSize) -> [ScrollSlot] {
        var slots: [ScrollSlot] = []
        for relative in 0...4 {
            guard let content = slotContent(relativeIndex: relative) else { break }
            slots.append(ScrollSlot(relative: relative, key: content.key, view: AnyView(slotView(content, size: size))))
        }
        for relative in stride(from: -1, through: -2, by: -1) {
            guard let content = slotContent(relativeIndex: relative) else { break }
            slots.append(ScrollSlot(relative: relative, key: content.key, view: AnyView(slotView(content, size: size))))
        }
        return slots
    }

    @ViewBuilder
    private func slotView(_ content: ScrollSlotContent, size: CGSize) -> some View {
        switch content {
        case .bookInfo:
            bookInfoPage(size: size)
        case .page(let resolved):
            VStack(alignment: .leading, spacing: 0) {
                // Real usage feedback, with a reference screenshot, wanted a chapter's title shown
                // inline the moment its first page comes into view (not just the top bar's own
                // title). Slots are stacked by their real height now, so the heading simply makes
                // a chapter's first slot a little taller instead of overlapping anything.
                if resolved.isFirstPageOfChapter {
                    chapterHeading(resolved.chapterTitle)
                }
                pageBlock(
                    resolved.pageIndex, layout: resolved.layout, isCurrentChapter: resolved.isCurrentChapter,
                    chapterIndex: resolved.chapterIndex
                )
            }
            .frame(width: size.width, alignment: .topLeading)
            // A clear break between chapters (the reference app leaves the rest of the screen
            // after a chapter's last line empty before the next title); between two pages of the
            // same chapter there is no extra gap at all.
            .padding(.bottom, resolved.isLastPageOfChapter ? max(size.height * 0.12, 48) : 0)
        }
    }

    /// The book's own page in front of chapter 1 -- real usage feedback: scrolling up past the
    /// first chapter used to show nothing but an empty screen. Shows the same things the detail
    /// page leads with (cover, name, author, source, intro).
    private func bookInfoPage(size: CGSize) -> some View {
        let textColor = theme.textColor(for: colorScheme, customText: Color(hex: customThemeTextHex))
        return VStack(spacing: 14) {
            Spacer(minLength: size.height * 0.08)
            AsyncImage(url: bookInfoForCover?.coverUrl.flatMap(URL.init(string:))) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(textColor.opacity(0.08))
                        .overlay {
                            Text(bookTitle)
                                .font(.headline)
                                .foregroundStyle(textColor.opacity(0.6))
                                .multilineTextAlignment(.center)
                                .padding(8)
                        }
                }
            }
            .frame(width: 120, height: 168)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 4)

            Text(bookTitle)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .foregroundStyle(textColor)
            if let author = bookAuthor ?? bookInfoForCover?.author, !author.isEmpty {
                Text(author)
                    .font(.subheadline)
                    .foregroundStyle(textColor.opacity(0.7))
            }
            HStack(spacing: 8) {
                ForEach(bookInfoTags, id: \.self) { tag in
                    Text(tag)
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(textColor.opacity(0.08), in: Capsule())
                        .foregroundStyle(textColor.opacity(0.75))
                }
            }
            if let intro = bookInfoForCover?.intro?.trimmingCharacters(in: .whitespacesAndNewlines), !intro.isEmpty {
                Text(intro)
                    .font(.subheadline)
                    .lineSpacing(4)
                    .foregroundStyle(textColor.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
            }
            Spacer(minLength: 24)
            Label(
                pageTurnStyle.isPaginated ? "点一下或向左滑开始阅读" : "上滑开始阅读",
                systemImage: pageTurnStyle.isPaginated ? "chevron.left" : "chevron.up"
            )
                .font(.caption)
                .foregroundStyle(textColor.opacity(0.45))
                .padding(.bottom, 24)
        }
        .padding(.horizontal, 8)
        .frame(width: size.width, alignment: .top)
        .frame(minHeight: size.height, alignment: .top)
    }

    private var bookInfoTags: [String] {
        var tags: [String] = [source.bookSourceName]
        if let kind = bookInfoForCover?.kind {
            tags += kind.split(whereSeparator: { ",，/ ".contains($0) }).map(String.init).filter { !$0.isEmpty }.prefix(2)
        }
        tags.append("共\(chapters.count)章")
        return tags.filter { !$0.isEmpty }
    }

    /// Loads what the book-info page shows -- the shelf copy first (no network), the source's
    /// detail page only when the shelf has neither a cover nor an intro.
    private func loadBookInfoForCover() async {
        guard bookInfoForCover == nil else { return }
        if let shelf = try? await env.shelfStore.book(bookUrl: bookUrl),
           shelf.coverUrl?.isEmpty == false || shelf.intro?.isEmpty == false {
            bookInfoForCover = BookInfo(
                name: shelf.name, author: shelf.author, intro: shelf.intro, coverUrl: shelf.coverUrl, tocUrl: shelf.tocUrl
            )
            return
        }
        if let info = try? await BookInfoService.fetchBookInfo(source: source, bookURL: bookUrl, httpClient: env.httpClient) {
            bookInfoForCover = info
        }
    }

    private enum ScrollSlotContent {
        case page(ResolvedPage)
        case bookInfo

        var key: String {
            switch self {
            case .bookInfo:
                return "bookInfo"
            case .page(let page):
                let range = page.layout.pages[page.pageIndex]
                return "\(page.chapterIndex):\(range.location):\(range.length)"
            }
        }
    }

    /// `resolvedPage`, plus the book-info page sitting right before chapter 1's first page.
    private func slotContent(relativeIndex: Int) -> ScrollSlotContent? {
        if let page = resolvedPage(relativeIndex: relativeIndex) { return .page(page) }
        if currentIndex == 0, pageLayout != nil, currentPageIndexInChapter + relativeIndex == -1 {
            return .bookInfo
        }
        return nil
    }

    /// Measured height of a slot (screen height until it has been rendered once), `nil` when
    /// there's no slot there.
    private func slotHeight(relativeIndex: Int) -> CGFloat? {
        guard let content = slotContent(relativeIndex: relativeIndex) else { return nil }
        return scrollOffsetState.heights[content.key] ?? scrollPageSize.height
    }

    private struct ResolvedPage {
        let layout: ChapterPageLayout
        let pageIndex: Int
        let chapterIndex: Int
        let chapterTitle: String
        let isFirstPageOfChapter: Bool
        var isLastPageOfChapter: Bool { pageIndex == layout.pages.count - 1 }
        /// Whether this slot's `layout` is `self.pageLayout` (the chapter `text`/`chapter`/
        /// `pageLayout` state already describes) rather than a neighboring `prevChapterPreview`'s/
        /// `nextChapterPreview`'s own pagination. `pageBlock`'s long-press menu needs this: its
        /// "朗读，从这里开始"/"添加书签" actions read `paragraphs`/`chapter`/`pageLayout` directly
        /// (the *current* chapter's state), which would be silently wrong -- attributing a bookmark
        /// to the wrong chapter, or starting read-aloud from an unrelated paragraph index -- if shown
        /// for a chunk that actually belongs to a neighboring chapter's preview slot instead. That
        /// preview sliver is only ever reachable mid-drag near a chapter boundary (see
        /// `scrollModeBody`'s `.clipped()` -- at rest only the current page is visible at all), but
        /// it *is* reachable, not hypothetical.
        let isCurrentChapter: Bool
    }

    /// Looks up which page belongs `relativeIndex` steps from `currentPageIndexInChapter` (-1 =
    /// previous page, 0 = current, +1 = next), crossing into `prevChapterPreview`'s/
    /// `nextChapterPreview`'s own pagination at the current chapter's first/last page exactly like
    /// Legado_Max's own up-to-3-page compositing (`ContentTextView.drawPage`/`TextPageFactory.
    /// relativePage`) does. `nil` when that page doesn't exist (yet, or ever -- start/end of book).
    private func resolvedPage(relativeIndex: Int) -> ResolvedPage? {
        let target = currentPageIndexInChapter + relativeIndex
        if let pageLayout, pageLayout.pages.indices.contains(target) {
            return ResolvedPage(
                layout: pageLayout, pageIndex: target, chapterIndex: chapter.index, chapterTitle: displayTitle(at: currentIndex),
                isFirstPageOfChapter: target == 0,
                isCurrentChapter: true
            )
        }
        if target < 0, let preview = prevChapterPreview, let layout = preview.pageLayout {
            let idx = layout.pages.count + target
            guard layout.pages.indices.contains(idx) else { return nil }
            return ResolvedPage(
                layout: layout, pageIndex: idx, chapterIndex: preview.index, chapterTitle: displayTitle(at: preview.index),
                isFirstPageOfChapter: idx == 0,
                isCurrentChapter: false
            )
        }
        if let pageLayout, target >= pageLayout.pages.count, let preview = nextChapterPreview, let layout = preview.pageLayout {
            let idx = target - pageLayout.pages.count
            guard layout.pages.indices.contains(idx) else { return nil }
            return ResolvedPage(
                layout: layout, pageIndex: idx, chapterIndex: preview.index, chapterTitle: displayTitle(at: preview.index),
                isFirstPageOfChapter: idx == 0,
                isCurrentChapter: false
            )
        }
        return nil
    }

    /// Commits a live offset against page/chapter boundaries exactly like Legado_Max's
    /// `ContentTextView.scroll` -- while `newOffset` sits strictly inside `(-pageHeight, pageHeight)`
    /// it's just how far the current page has visually scrolled, nothing else changes. The instant it
    /// would reach or exceed one full page's height in either direction, this steps `currentPageIndexInChapter`
    /// (and, at a chapter's own boundary, the whole prev/cur/next window -- see `stepToNextPage`/
    /// `stepToPreviousPage`) by exactly one and subtracts that page's height back out, so the
    /// *visual* motion stays perfectly continuous across the crossing: there's never a moment where
    /// the screen jumps, freezes, or shows the wrong chapter's content, because the crossing *is*
    /// the state update, not something inferred afterward. Clamps instead of scrolling past content
    /// that doesn't exist yet (start/end of the whole book, or a neighboring chapter's preview
    /// genuinely hasn't loaded).
    /// Returns `true` when the offset had to be clamped at the start/end of what's loaded (book
    /// boundary, or the neighboring chapter not ready yet) -- a fling stops there.
    @discardableResult
    private func commitPageOffset(_ newOffset: CGFloat) -> Bool {
        var offset = newOffset
        var clamped = false
        let screenHeight = scrollPageSize.height
        guard screenHeight > 0 else {
            dragOffset = 0
            return true
        }
        // Invariant after this: the current page is the one covering the top edge of the screen,
        // i.e. `offset` sits in `(-currentHeight, 0]` -- except while the book-info page in front
        // of chapter 1 is pulled into view, which isn't a page of its own (offset up to its height).
        // Slots have their own measured heights now (not one fixed screen height), so each
        // crossing subtracts exactly the height of the page being crossed.
        while let currentHeight = slotHeight(relativeIndex: 0), offset <= -currentHeight {
            guard stepToNextPage() else { break }
            offset += currentHeight
        }
        while offset > 0 {
            guard let previous = slotContent(relativeIndex: -1) else { break }
            if case .bookInfo = previous { break }
            let previousHeight = slotHeight(relativeIndex: -1) ?? screenHeight
            guard stepToPreviousPage() else { break }
            offset -= previousHeight
        }
        // End of what's loaded below (end of the book, or the next chapter not fetched yet): stop
        // once the last line reaches the bottom of the screen instead of scrolling into nothing.
        var below: CGFloat = 0
        var relative = 0
        var reachedEnd = false
        while below < screenHeight * 2 {
            guard let height = slotHeight(relativeIndex: relative) else {
                reachedEnd = true
                break
            }
            below += height
            relative += 1
        }
        if reachedEnd, offset + below < screenHeight {
            offset = screenHeight - below
            clamped = true
        }
        // Start of what's loaded above.
        if offset > 0 {
            if case .bookInfo? = slotContent(relativeIndex: -1) {
                let infoHeight = slotHeight(relativeIndex: -1) ?? screenHeight
                if offset > infoHeight {
                    offset = infoHeight
                    clamped = true
                }
            } else {
                offset = 0
                clamped = true
            }
        }
        // Real-device testing: holding a finger down past a page boundary (not lifting, sometimes
        // barely moving at all) kept advancing pages over and over for as long as the touch stayed
        // down. Root cause -- `scrollModeBody`'s `.onChanged` always recomputes `newOffset` as
        // `dragGestureBaseOffset + value.translation.height`, an *absolute* target from the gesture's
        // fixed starting point, not an incremental delta since the last call. Real touch hardware
        // keeps redelivering `.onChanged` continuously while a finger is down -- natural hand tremor
        // alone produces a stream of near-identical `translation` values even when the finger "isn't
        // moving." Every one of those redeliveries was recomputing the *same* already-consumed
        // pre-crossing total from the untouched baseline and re-running the exact same page advance
        // against it, because nothing here ever told `dragGestureBaseOffset` that part of its
        // distance had already been spent. Subtracting exactly what this call consumed
        // (`newOffset - offset`) back out of it means the next callback -- even carrying the same raw
        // `translation.height` as this one -- recomputes the already-settled `offset`, not the
        // original oversized `newOffset`, so it becomes a no-op instead of repeating the crossing.
        dragGestureBaseOffset -= (newOffset - offset)
        dragOffset = offset
        return clamped
    }

    /// Advances exactly one page forward, crossing into `nextChapterPreview` (a pure pointer-shuffle
    /// promotion, see `commitToNextChapterPreview`) at the current chapter's last page -- `false`
    /// when nothing further is available yet (preview not ready, or this is the last chapter),
    /// which `commitPageOffset` treats as "clamp here, don't scroll past it."
    private func stepToNextPage() -> Bool {
        if let pageLayout, currentPageIndexInChapter + 1 < pageLayout.pages.count {
            currentPageIndexInChapter += 1
            noteReadingActivity()
            saveReadingProgress()
            return true
        }
        guard let preview = nextChapterPreview, preview.pageLayout != nil else { return false }
        commitToNextChapterPreview(preview, arrivingAtPageIndex: 0)
        return true
    }

    /// Exact mirror of `stepToNextPage`, facing backward -- lands on `prevChapterPreview`'s own
    /// *last* page when crossing into it, matching where a physical book would be.
    private func stepToPreviousPage() -> Bool {
        if currentPageIndexInChapter > 0 {
            currentPageIndexInChapter -= 1
            noteReadingActivity()
            saveReadingProgress()
            return true
        }
        guard let preview = prevChapterPreview, let previewLayout = preview.pageLayout,
              !previewLayout.pages.isEmpty else { return false }
        commitToPrevChapterPreview(preview, arrivingAtPageIndex: previewLayout.pages.count - 1)
        return true
    }

    /// Animated single-page turn for volume keys, tap zones, and auto-scroll -- as opposed to a live
    /// finger-drag's immediate, un-animated `commitPageOffset` calls. Slides `dragOffset` a full page
    /// under `withAnimation` first, matching Legado_Max's own distinction between raw drag tracking
    /// (`ScrollPageDelegate.onScroll`, immediate) and a tap/button-triggered turn (`nextPageByAnim`/
    /// `prevPageByAnim`, animated via `Scroller.startScroll`) -- then defers the actual page-index
    /// commit until that slide would have visually finished, exactly like
    /// `PagedChapterReaderView.beginTransition`'s own `pendingTransitionTask` does for its 3 non-
    /// `.scroll` styles. Ignores new requests while one is still animating (same guard
    /// `beginTransition` uses) rather than queuing them up.
    private func animatedPageStep(direction: Int) {
        guard pendingPageStepTask == nil else { return }
        flingDriver.stop()
        let screenHeight = scrollPageSize.height
        guard screenHeight > 0 else { return }
        // Pages have their own heights now, so a tap/volume-key turn scrolls by one screen (less
        // a line, so the last line read stays visible at the top) -- `commitPageOffset` crosses
        // however many page boundaries that covers and clamps at the ends of what's loaded.
        let overlap = CGFloat(fontSize + lineSpacing)
        let distance = max(screenHeight - overlap, screenHeight * 0.5)
        var targetOffset: CGFloat = direction > 0 ? dragOffset - distance : dragOffset + distance
        // Don't animate past the ends of what's loaded (the commit would only snap it back).
        if direction > 0 {
            var below: CGFloat = 0
            var relative = 0
            while let height = slotHeight(relativeIndex: relative), relative <= 4 {
                below += height
                relative += 1
            }
            if slotHeight(relativeIndex: relative) == nil {
                targetOffset = max(targetOffset, min(screenHeight - below, dragOffset))
            }
        } else {
            var above: CGFloat = 0
            var relative = -1
            while let height = slotHeight(relativeIndex: relative), relative >= -2 {
                above += height
                relative -= 1
            }
            if slotHeight(relativeIndex: relative) == nil {
                targetOffset = min(targetOffset, max(above, dragOffset))
            }
        }
        guard abs(targetOffset - dragOffset) > 1 else { return }
        animateAndCommit(to: targetOffset, duration: 0.25, animation: .easeInOut(duration: 0.25))
    }

    /// Inertial scrolling after a released drag: each display frame advances `dragOffset` by the
    /// exact exponential-deceleration displacement (`ScrollDeceleration`, UIScrollView's normal
    /// rate) and commits it, so page/chapter boundaries are crossed one at a time exactly like a
    /// live drag -- unlike the old version, a hard flick can now travel several pages, because the
    /// three slots are re-resolved every time a boundary is committed. Stops when the velocity
    /// dies out, at the end of loaded content, or the moment a finger touches down again.
    private func startFling(velocity: CGFloat) {
        guard abs(velocity) > ScrollDeceleration.stopVelocity * 4, scrollPageSize.height > 0 else { return }
        var currentVelocity = Double(velocity)
        flingDriver.start { dt in
            let step = ScrollDeceleration.advance(velocity: currentVelocity, dt: dt)
            currentVelocity = step.velocity
            let clamped = commitPageOffset(dragOffset + CGFloat(step.displacement))
            return !clamped && abs(currentVelocity) > ScrollDeceleration.stopVelocity
        }
    }

    /// Driver behind `animatedPageStep`: slide `dragOffset` to `target` under
    /// `animation` immediately, but defer the actual page/chapter-crossing commit (`commitPageOffset`)
    /// until that slide would have visually finished -- exactly `PagedChapterReaderView.
    /// beginTransition`'s own `pendingTransitionTask` pattern for its 3 non-`.scroll` styles, and
    /// distinct from a live finger-drag's immediate, un-animated `commitPageOffset` calls in
    /// `scrollModeBody`'s `.onChanged`.
    private func animateAndCommit(to target: CGFloat, duration: Double, animation: Animation) {
        withAnimation(animation) {
            dragOffset = target
        }
        pendingPageStepTask = Task {
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            commitPageOffset(target)
            pendingPageStepTask = nil
        }
    }

    /// Renders one screen-measured page's worth of chunks. `chunkOffset == 0` needing special
    /// handling is the one real subtlety `ChapterPageLayout` warns about in its own doc comment: a
    /// paragraph that got split mid-way by pagination (it doesn't happen to end exactly at this
    /// page's boundary) shows up as the *last* chunk of one page and the *first* chunk of the next,
    /// both sharing the same `paragraphIndex` -- indenting that continuation chunk as if it were a
    /// fresh paragraph start would visibly indent text mid-sentence, which is wrong. Comparing this
    /// page's first chunk's `paragraphIndex` against the *previous* page's last chunk catches exactly
    /// that case (verified by `ChapterPageLayoutTests`'s own mid-paragraph-split fixture).
    @ViewBuilder
    private func pageBlock(_ index: Int, layout: ChapterPageLayout, isCurrentChapter: Bool, chapterIndex: Int) -> some View {
        let chunks = layout.visibleChunks(forPage: index)
        let previousPageLastParagraphIndex = index > 0 ? layout.visibleChunks(forPage: index - 1).last?.paragraphIndex : nil
        let anchored = anchoredAnnotations(chapterIndex: chapterIndex, chapterText: layout.chapterText)
        VStack(alignment: .leading, spacing: paragraphSpacing) {
            ForEach(Array(chunks.enumerated()), id: \.offset) { chunkOffset, chunk in
                let isContinuation = chunkOffset == 0 && chunk.paragraphIndex == previousPageLastParagraphIndex
                let marks = AnnotationAnchor.marks(anchored, inPieceAt: chunk.startOffset, length: (chunk.text as NSString).length)
                paragraphView(chunk.text, indented: !isContinuation, marks: marks)
                .padding(.horizontal, 4)
                .background(
                    isReadAloudSpeaking && chunk.paragraphIndex == readAloudCurrentParagraphIndex
                        ? Color.accentColor.opacity(0.15) : Color.clear
                )
                // Real usage feedback pointed at a reference app whose long-press popup has custom
                // 净化/全文搜索/百科/网络搜索 buttons instead of the plain system Copy/Look Up/Share
                // menu `.textSelection(.enabled)` used to show here. Getting arbitrary drag-selected
                // *substrings* the way Legado's own selection handles do would need a `UITextView`
                // bridge (`.textSelection` has no hook to inject custom items, and SwiftUI `Text` has
                // no selection-change callback at all) -- routing one through this exact rendering
                // path risks real interference with `scrollModeBody`'s `DragGesture(minimumDistance:
                // 0, ...)`, which needs to win every touch from pixel zero to tell a tap from a page-
                // turn drag; a competing UIKit gesture recognizer sitting underneath it is a genuine,
                // unverifiable-without-a-device risk to the one interaction this reader has had the
                // most real bugs in. `.contextMenu` sidesteps that entirely -- it's SwiftUI's own
                // long-press-to-menu primitive (not a raw UIKit recognizer bolted on), designed to
                // coexist with other gestures on the same view tree, so the worst case is a slightly
                // less responsive long-press, never a broken page-turn. Scoped to whichever whole
                // paragraph was pressed rather than an arbitrary substring (a real, honest difference
                // from Legado's drag-handle selection, not a fake stand-in for it) -- each action
                // below reuses an already-existing feature (`DictLookupView`/`WebSearchPanelView`/
                // `ChapterContentSearchView`'s `initial*` params were literally built for and left
                // unwired for exactly this hookup, see their own doc comments) rather than
                // introducing new ones. `isCurrentChapter` (see `ResolvedPage`'s doc comment) hides
                // the two actions that read *current-chapter* state (朗读/书签) when this chunk
                // actually belongs to a neighboring chapter's preview slot, so those two can't ever
                // silently act against the wrong chapter.
                .contextMenu {
                    paragraphContextMenuItems(chunk, isCurrentChapter: isCurrentChapter, annotationIds: marks.map(\.annotationId))
                }
            }
        }
        // No vertical padding of its own: consecutive pages are stacked edge to edge, so the gap
        // between one page's last line and the next page's first line is just the normal spacing
        // -- line spacing when a paragraph continues onto the next page, paragraph spacing when the
        // next page starts a new one.
        .padding(.bottom, nextPageContinuesParagraph(index, layout: layout) ? lineSpacing : paragraphSpacing)
    }

    private func nextPageContinuesParagraph(_ index: Int, layout: ChapterPageLayout) -> Bool {
        guard let last = layout.visibleChunks(forPage: index).last?.paragraphIndex,
              let next = layout.visibleChunks(forPage: index + 1).first?.paragraphIndex else { return false }
        return last == next
    }

    /// The custom long-press menu's actual items -- see `pageBlock`'s `.contextMenu` doc comment for
    /// why this exists instead of `.textSelection`'s system menu. Every action operates on
    /// `chunk.text` (the whole pressed paragraph, this reader's unit of selection) except 朗读/书签,
    /// which additionally need `chunk.paragraphIndex` to mean an index into the *current* chapter's
    /// `paragraphs`/`pageLayout` -- see `ResolvedPage.isCurrentChapter`'s doc comment for why those
    /// two are hidden entirely (rather than shown and risking acting on the wrong chapter) when
    /// `isCurrentChapter` is false.
    @ViewBuilder
    private func paragraphContextMenuItems(
        _ chunk: ChapterPageLayout.Chunk, isCurrentChapter: Bool, annotationIds: [String] = []
    ) -> some View {
        if let address = ChapterImage.url(in: chunk.text) {
            imageContextMenuItems(address: address, chunk: chunk, isCurrentChapter: isCurrentChapter)
        } else {
            annotationMenuItems(ids: annotationIds)
            textContextMenuItems(chunk, isCurrentChapter: isCurrentChapter)
        }
    }

    /// The 划线 under a long-pressed paragraph: open one to edit it or its 笔记.
    @ViewBuilder
    private func annotationMenuItems(ids: [String]) -> some View {
        let marked = annotations.filter { ids.contains($0.id) }
        if marked.count == 1, let only = marked.first {
            Button {
                editingAnnotation = only
            } label: {
                Label(only.hasNote ? "查看笔记" : "编辑划线", systemImage: "highlighter")
            }
        } else if !marked.isEmpty {
            Menu {
                ForEach(marked) { annotation in
                    Button(String(annotation.text.prefix(18))) { editingAnnotation = annotation }
                }
            } label: {
                Label("划线（\(marked.count)）", systemImage: "highlighter")
            }
        }
    }

    /// A picture's long-press menu: the text actions make no sense for an `<img>` line.
    @ViewBuilder
    private func imageContextMenuItems(address: String, chunk: ChapterPageLayout.Chunk, isCurrentChapter: Bool) -> some View {
        Button {
            viewedImage = ViewedChapterImage(address: address)
        } label: {
            Label("查看大图", systemImage: "arrow.up.left.and.arrow.down.right")
        }
        Button {
            UIPasteboard.general.string = RuleURLOptions.parse(address).url
        } label: {
            Label("复制图片链接", systemImage: "link")
        }
        if isCurrentChapter {
            Button {
                addBookmark(forParagraph: chunk)
            } label: {
                Label("添加书签", systemImage: "bookmark")
            }
        }
    }

    @ViewBuilder
    private func textContextMenuItems(_ chunk: ChapterPageLayout.Chunk, isCurrentChapter: Bool) -> some View {
        Button {
            openTextSelection(for: chunk, isCurrentChapter: isCurrentChapter)
        } label: {
            Label("选择文字", systemImage: "selection.pin.in.out")
        }
        Button {
            UIPasteboard.general.string = chunk.text
        } label: {
            Label("复制", systemImage: "doc.on.doc")
        }
        Button {
            paragraphMenuText = chunk.text
            isShowingParagraphShareSheet = true
        } label: {
            Label("分享", systemImage: "square.and.arrow.up")
        }
        if isCurrentChapter {
            Button {
                beginReadAloud(startIndex: chunk.paragraphIndex)
            } label: {
                Label("朗读，从这里开始", systemImage: "waveform")
            }
            Button {
                addBookmark(forParagraph: chunk)
            } label: {
                Label("添加书签", systemImage: "bookmark")
            }
        }
        Button {
            paragraphMenuText = chunk.text
            isShowingDictLookup = true
        } label: {
            Label("查词典", systemImage: "character.book.closed")
        }
        Button {
            paragraphMenuText = chunk.text
            isShowingContentSearch = true
        } label: {
            Label("搜索本书", systemImage: "magnifyingglass")
        }
        Button {
            paragraphMenuText = chunk.text
            isShowingWebSearch = true
        } label: {
            Label("网络搜索", systemImage: "globe")
        }
        Button {
            paragraphMenuText = chunk.text
            isShowingReplaceRuleSeed = true
        } label: {
            Label("新建净化规则", systemImage: "wand.and.stars")
        }
    }

    /// Always adds a fresh bookmark (matching Legado's `menu_bookmark` -- "书签" on the long-press
    /// menu creates one, it isn't a toggle the way the toolbar's 书签 button is) at the pressed
    /// paragraph's exact character offset, independent of whichever page/paragraph is actually
    /// current -- `pageLayout` is captured here (not `currentPageIndexInChapter`) precisely because
    /// the long-pressed paragraph might not be the page's first one.
    /// One chapter's 划线 placed in its text (see `AnnotationAnchor`).
    private func anchoredAnnotations(chapterIndex: Int, chapterText: String) -> [AnchoredAnnotation] {
        let inChapter = annotations.filter { $0.chapterIndex == chapterIndex }
        guard !inChapter.isEmpty else { return [] }
        return AnnotationAnchor.anchored(inChapter, in: chapterText)
    }

    private var currentChapterAnnotations: [AnchoredAnnotation] {
        anchoredAnnotations(chapterIndex: chapter.index, chapterText: text)
    }

    private func reloadAnnotations() async {
        annotations = (try? await env.annotationStore.annotations(bookKey: bookUrl)) ?? []
    }

    /// 划线 / 写笔记 from 选择文字, saved against the current chapter's text.
    private func addAnnotation(range: NSRange, style: TextAnnotation.Style, color: AnnotationColor, openEditor: Bool) {
        guard let selection = AnnotationAnchor.trimmedSelection(range, in: text) else { return }
        let annotation = TextAnnotation(
            bookKey: bookUrl, bookTitle: bookTitle, bookAuthor: bookAuthor ?? "",
            chapterIndex: chapter.index, chapterTitle: displayTitle(at: currentIndex),
            startOffset: selection.range.location, text: selection.text, style: style, color: color
        )
        annotations.append(annotation)
        annotations.sort(by: TextAnnotation.readingOrder)
        Task { try? await env.annotationStore.save(annotation) }
        if openEditor { editingAnnotation = annotation }
    }

    private func saveAnnotation(_ annotation: TextAnnotation) {
        if let index = annotations.firstIndex(where: { $0.id == annotation.id }) {
            annotations[index] = annotation
        } else {
            annotations.append(annotation)
        }
        Task { try? await env.annotationStore.save(annotation) }
    }

    private func deleteAnnotation(_ annotation: TextAnnotation) {
        annotations.removeAll { $0.id == annotation.id }
        Task { try? await env.annotationStore.remove(id: annotation.id) }
    }

    private func addBookmark(forParagraph chunk: ChapterPageLayout.Chunk) {
        let offset = pageLayout?.characterOffset(forParagraphIndex: chunk.paragraphIndex)
        let bookmark = Bookmark(
            isLocal: false, bookSourceUrl: source.bookSourceUrl, bookIdentifier: bookUrl,
            tocUrl: tocUrl, bookTitle: bookTitle, chapterIndex: chapter.index, chapterTitle: chapter.title,
            characterOffset: offset, excerpt: Bookmark.makeExcerpt(from: chunk.text)
        )
        Task {
            try? await env.bookmarkStore.add(bookmark)
            isCurrentChapterBookmarked = true
        }
    }

    private func load() async {
        if justCommittedFromPreview {
            // A seamless preview-commit (see `commitToNextChapterPreview`) already set `text`/
            // `matchedReplaceRules` correctly for this `currentIndex` without any network round trip
            // -- re-running the full fetch+purify pipeline here (which `.task(id:)` would otherwise
            // trigger just from `currentIndex` changing) would both waste a redundant fetch and,
            // worse, flash the loading spinner over content that's already sitting on screen mid-
            // scroll, undoing the whole point of committing seamlessly in the first place.
            justCommittedFromPreview = false
            return
        }
        isLoading = true
        errorMessage = nil
        verificationRequest = nil
        do {
            let cached = try? await env.chapterCacheStore.chapter(bookUrl: bookUrl, index: chapter.index)
            let content: ChapterContent
            if let cached {
                content = cached
            } else {
                content = try await ContentService.fetchContent(
                    source: source, chapter: chapter, httpClient: env.httpClient,
                    nextChapterUrl: chapters.indices.contains(currentIndex + 1) ? chapters[currentIndex + 1].url : nil
                )
            }
            let replaceRules = (try? await env.replaceRuleStore.enabled()) ?? []
            let purified = ReplaceRuleApplier.applyReportingMatches(replaceRules, to: content.text, bookName: bookTitle, sourceUrl: source.bookSourceUrl)
            text = applyChineseConversion(purified.result)
            matchedReplaceRules = purified.matchedRules
            highlightRules = (try? await env.highlightRuleStore.enabled()) ?? []
            await refreshDisplayTitles(rules: replaceRules)
            try? await env.shelfStore.updateProgress(
                bookUrl: bookUrl, chapterIndex: chapter.index, chapterTitle: chapter.title, characterOffset: 0
            )
            isCurrentChapterBookmarked = (try? await env.bookmarkStore.isBookmarked(
                bookIdentifier: bookUrl, chapterIndex: chapter.index
            )) ?? false
            // Resuming mid-chapter (see `init`'s `resumeCharacterOffset` doc comment) is handled in
            // `repaginateForScroll` now, not here -- converting a saved character offset into a
            // scroll target needs the actual page layout (which page's `NSRange` contains that
            // offset), and this function has no access to that; `pendingResumeCharacterOffset` stays
            // set until pagination runs against this chapter's real (non-empty) text and consumes it.
        } catch {
            if let request = HumanVerificationRequest(error: error) {
                verificationRequest = request
            } else {
                errorMessage = "\(error)"
            }
        }
        isLoading = false
        if syncsCloudProgress, !hasPulledCloudProgress, errorMessage == nil, !text.isEmpty {
            hasPulledCloudProgress = true
            Task { await pullCloudProgress() }
        }
        if pendingAutoReadAloud, !text.isEmpty {
            pendingAutoReadAloud = false
            beginReadAloud(startIndex: paragraphIndex(atCharacterOffset: pendingResumeCharacterOffset ?? 0))
        }
        prefetchUpcomingChapters()
        prefetchPreviousChapters()
        await loadPrevChapterPreview()
        await loadNextChapterPreview()
    }

    /// Prefetches and fully purifies+paginates the *previous* chapter's content ahead of time so it
    /// can be prepended above the current chapter's own heading (see `prevChapterPreview`'s doc
    /// comment for why) -- exact mirror of `loadNextChapterPreview`, just facing the other direction.
    private func loadPrevChapterPreview() async {
        let prevIndex = currentIndex - 1
        guard chapters.indices.contains(prevIndex) else {
            prevChapterPreview = nil
            return
        }
        let prevChapter = chapters[prevIndex]
        let cached = try? await env.chapterCacheStore.chapter(bookUrl: bookUrl, index: prevIndex)
        let content: ChapterContent
        if let cached {
            content = cached
        } else {
            guard let fetched = try? await ContentService.fetchContent(
                source: source, chapter: prevChapter, httpClient: env.httpClient,
                nextChapterUrl: chapters.indices.contains(prevIndex + 1) ? chapters[prevIndex + 1].url : nil
            ) else {
                prevChapterPreview = nil
                return
            }
            content = fetched
        }
        // Guards against a stale response landing after the user has already moved past this
        // chapter some other way (e.g. jumped via TOC/search while this fetch was still in flight).
        guard prevIndex == currentIndex - 1 else { return }
        let replaceRules = (try? await env.replaceRuleStore.enabled()) ?? []
        let purified = ReplaceRuleApplier.applyReportingMatches(replaceRules, to: content.text, bookName: bookTitle, sourceUrl: source.bookSourceUrl)
        let previewText = applyChineseConversion(purified.result)
        var preview = AdjacentChapterPreview(
            index: prevIndex, title: prevChapter.title, text: previewText, matchedRules: purified.matchedRules
        )
        if !pageTurnStyle.isPaginated, scrollPageSize.width > 0, scrollPageSize.height > 0 {
            let font = ReaderFontOption.uiFont(fontName, size: fontSize)
            let pages = ChapterPaginator.paginate(
                text: previewText, font: font, lineSpacing: lineSpacing, paragraphSpacing: paragraphSpacing,
                pageSize: scrollPageSize
            )
            preview.pageLayout = ChapterPageLayout(paragraphs: previewText.components(separatedBy: "\n"), pages: pages)
        }
        prevChapterPreview = preview
    }

    /// Prefetches and fully purifies+paginates the *next* chapter's content ahead of time so it can
    /// be appended right below the current chapter's own pages (see `nextChapterPreview`'s doc
    /// comment for why). Reuses `ChapterCacheStore` -- the same cache `prefetchUpcomingChapters`
    /// already warms -- so this is usually an instant cache hit rather than a second network
    /// request racing that one. Skips pagination (leaves `pageLayout` `nil` on the returned preview)
    /// if `scrollPageSize` hasn't been measured yet or the reader is in a paginated style --
    /// `stepToNextPage` only crosses into a preview once its `pageLayout` is actually ready.
    private func loadNextChapterPreview() async {
        let nextIndex = currentIndex + 1
        guard chapters.indices.contains(nextIndex) else {
            nextChapterPreview = nil
            return
        }
        let nextChapter = chapters[nextIndex]
        let cached = try? await env.chapterCacheStore.chapter(bookUrl: bookUrl, index: nextIndex)
        let content: ChapterContent
        if let cached {
            content = cached
        } else {
            guard let fetched = try? await ContentService.fetchContent(
                source: source, chapter: nextChapter, httpClient: env.httpClient,
                nextChapterUrl: chapters.indices.contains(nextIndex + 1) ? chapters[nextIndex + 1].url : nil
            ) else {
                nextChapterPreview = nil
                return
            }
            content = fetched
        }
        // Guards against a stale response landing after the user has already moved past this
        // chapter some other way (e.g. jumped via TOC/search while this fetch was still in flight).
        guard nextIndex == currentIndex + 1 else { return }
        let replaceRules = (try? await env.replaceRuleStore.enabled()) ?? []
        let purified = ReplaceRuleApplier.applyReportingMatches(replaceRules, to: content.text, bookName: bookTitle, sourceUrl: source.bookSourceUrl)
        let previewText = applyChineseConversion(purified.result)
        var preview = AdjacentChapterPreview(
            index: nextIndex, title: nextChapter.title, text: previewText, matchedRules: purified.matchedRules
        )
        if !pageTurnStyle.isPaginated, scrollPageSize.width > 0, scrollPageSize.height > 0 {
            let font = ReaderFontOption.uiFont(fontName, size: fontSize)
            let pages = ChapterPaginator.paginate(
                text: previewText, font: font, lineSpacing: lineSpacing, paragraphSpacing: paragraphSpacing,
                pageSize: scrollPageSize
            )
            preview.pageLayout = ChapterPageLayout(paragraphs: previewText.components(separatedBy: "\n"), pages: pages)
        }
        nextChapterPreview = preview
    }

    /// Promotes an already-fetched-and-purified-and-paginated preview straight to "current" -- no
    /// network round trip, no re-pagination needed: the preview's pages already exist, so promoting
    /// it just relabels which pages count as "the current chapter" for read-aloud/highlight/bookmark/
    /// position-tracking purposes. `justCommittedFromPreview` stops `load()` from redundantly
    /// re-fetching content that's already sitting there (see its own doc comment) -- unlike the old
    /// `ScrollView`-based reader, there's no separate "reset the scroll position" step to also
    /// suppress here, since `dragOffset`/`currentPageIndexInChapter` were already updated by
    /// whichever caller (a live drag's `commitPageOffset`, or an animated `animatedPageStep`)
    /// triggered this crossing in the first place -- nothing about what's on screen jumps.
    /// `arrivingAtPageIndex` is which page of `preview` the crossing actually landed on -- 0 for an
    /// animated/button-triggered turn, but not necessarily 0 for a live drag, since a fast swipe can
    /// cross straight into the middle of the next chapter's first visible page.
    ///
    /// The chapter that was "current" until now becomes the new `prevChapterPreview` for free -- it's
    /// already fully fetched/purified/paginated, so no refetch is needed, exactly mirroring
    /// Legado_Max's `ReadBook.moveToNextChapter` (`prevTextChapter = curTextChapter; curTextChapter =
    /// nextTextChapter`): the 3-chapter window slides by one instead of growing or shrinking.
    private func commitToNextChapterPreview(_ preview: AdjacentChapterPreview, arrivingAtPageIndex: Int) {
        justCommittedFromPreview = true
        isSeamlessChapterTransition = true
        prevChapterPreview = AdjacentChapterPreview(
            index: currentIndex, title: chapter.title, text: text, matchedRules: matchedReplaceRules, pageLayout: pageLayout
        )
        currentIndex = preview.index
        text = preview.text
        matchedReplaceRules = preview.matchedRules
        pageLayout = preview.pageLayout
        lastPaginatedScrollText = preview.text
        currentPageIndexInChapter = arrivingAtPageIndex
        nextChapterPreview = nil
        Task {
            try? await env.shelfStore.updateProgress(
                bookUrl: bookUrl, chapterIndex: preview.index, chapterTitle: preview.title, characterOffset: 0
            )
            isCurrentChapterBookmarked = (try? await env.bookmarkStore.isBookmarked(
                bookIdentifier: bookUrl, chapterIndex: preview.index
            )) ?? false
        }
        Task { await loadNextChapterPreview() }
        prefetchUpcomingChapters()
        prefetchPreviousChapters()
    }

    /// Exact mirror of `commitToNextChapterPreview`, facing backward: the chapter that was "current"
    /// becomes the new `nextChapterPreview` for free (no refetch), matching Legado_Max's
    /// `ReadBook.moveToPrevChapter` (`nextTextChapter = curTextChapter; curTextChapter =
    /// prevTextChapter`).
    private func commitToPrevChapterPreview(_ preview: AdjacentChapterPreview, arrivingAtPageIndex: Int) {
        justCommittedFromPreview = true
        isSeamlessChapterTransition = true
        nextChapterPreview = AdjacentChapterPreview(
            index: currentIndex, title: chapter.title, text: text, matchedRules: matchedReplaceRules, pageLayout: pageLayout
        )
        currentIndex = preview.index
        text = preview.text
        matchedReplaceRules = preview.matchedRules
        pageLayout = preview.pageLayout
        lastPaginatedScrollText = preview.text
        currentPageIndexInChapter = arrivingAtPageIndex
        prevChapterPreview = nil
        Task {
            try? await env.shelfStore.updateProgress(
                bookUrl: bookUrl, chapterIndex: preview.index, chapterTitle: preview.title, characterOffset: 0
            )
            isCurrentChapterBookmarked = (try? await env.bookmarkStore.isBookmarked(
                bookIdentifier: bookUrl, chapterIndex: preview.index
            )) ?? false
        }
        Task { await loadPrevChapterPreview() }
        prefetchUpcomingChapters()
        prefetchPreviousChapters()
    }

    /// Same shape as `PagedChapterReaderView.paginationKey` -- everything that can change how a
    /// chapter's text breaks into pages (the text itself, font size, line/paragraph spacing, and the
    /// measured screen area) is part of the key, so `.task(id:)` only re-paginates when something
    /// that actually affects page breaks changes, not on every unrelated body re-evaluation.
    private func scrollPaginationKey(size: CGSize) -> String {
        "\(text.count)-\(text.hashValue)-\(fontSize)-\(fontName)-\(fontActivation)-\(fontWeightRaw)-\(letterSpacing)-\(lineSpacing)-\(paragraphSpacing)-\(Int(size.width))-\(Int(size.height))"
    }

    /// Real, TextKit-measured pagination for `.scroll` mode -- see `pageLayout`'s doc comment for
    /// why this reuses the exact same `ChapterPaginator`/`ChapterPageLayout` machinery
    /// `PagedChapterReaderView` already uses for its own 4 paginated styles, rather than a second,
    /// separately-risked implementation. Also the single place that consumes
    /// `pendingResumeCharacterOffset` (see `init`'s doc comment): converting a saved character
    /// offset into a target page needs to know *which page's `NSRange` contains that offset*, which
    /// only exists once pagination has actually run. Doesn't need to touch `dragOffset` at all --
    /// `.onChange(of: currentIndex)` already reset it to 0 for a hard `goTo` jump before this ever
    /// runs, and a seamless crossing-commit already adjusted it correctly itself (see
    /// `commitPageOffset`'s doc comment) using the screen's own measured height, which doesn't
    /// depend on which chapter's text this is re-paginating. This is the one big simplification the
    /// move away from a native `ScrollView` bought: no scroll-position compensation to get right,
    /// because nothing here ever needs to re-anchor a scroll offset in the first place.
    private func repaginateForScroll(size: CGSize) async {
        guard size.width > 0, size.height > 0, !text.isEmpty else { return }
        scrollPageSize = size
        let font = ReaderFontOption.uiFont(fontName, size: fontSize)
        let pages = ChapterPaginator.paginate(
            text: text, font: font, lineSpacing: lineSpacing, paragraphSpacing: paragraphSpacing, pageSize: size
        )
        guard !Task.isCancelled else { return }
        let newLayout = ChapterPageLayout(paragraphs: paragraphs, pages: pages)

        let isSameChapterReflow = lastPaginatedScrollText == text
        if isSameChapterReflow, let oldLayout = pageLayout, oldLayout.pages.indices.contains(currentPageIndexInChapter) {
            // Only a reading-settings slider changed (font/margins/etc), not the chapter -- try to
            // stay on roughly the same paragraph instead of jumping back to page 1.
            let anchorParagraph = oldLayout.visibleChunks(forPage: currentPageIndexInChapter).first?.paragraphIndex ?? 0
            currentPageIndexInChapter = newLayout.pageIndex(forParagraphIndex: anchorParagraph)
        } else {
            // A genuinely new chapter -- `pageAnchor` matters here the same way it does for
            // `PagedChapterReaderView.repaginate`'s `initialAnchor`: `.last` for continuing to page
            // backward past a chapter's first page (see `goTo`'s doc comment), `.first` (page 0)
            // for every other entry into a fresh chapter.
            currentPageIndexInChapter = pageAnchor == .first ? 0 : max(newLayout.pages.count - 1, 0)
        }
        pageLayout = newLayout
        lastPaginatedScrollText = text

        // Re-paginates both adjacent-chapter previews on *every* run here, not just once when
        // `pageLayout` is still `nil` -- real usage feedback: after enlarging the font, the current
        // chapter reflowed correctly, but scrolling into the next/previous chapter still showed the
        // old, stale page breaks computed under the old font size, since a one-shot nil-check never
        // revisits a preview that already has a `pageLayout`. `loadNextChapterPreview`/
        // `loadPrevChapterPreview` skipping pagination when `scrollPageSize` isn't known yet also
        // means this is genuinely the *first* pagination for a brand-new preview essentially every
        // time (see their own doc comments: `prefetchUpcomingChapters` keeps neighboring chapters'
        // content warm enough that the cache hit routinely beats this function's own TextKit work),
        // so this one unconditional pass covers both "never paginated yet" and "stale from an old
        // font size" with the same code path. Neither of these can shift what's currently on screen
        // out from under the user the way it could when this reader appended/prepended them into one
        // shared `ScrollView` -- each of `resolvedPage`'s 3 slots is independently positioned, so a
        // preview's page count changing just means its *own* slot shows different content next time
        // it's resolved, nothing moves.
        if var next = nextChapterPreview {
            let nextPages = ChapterPaginator.paginate(
                text: next.text, font: font, lineSpacing: lineSpacing, paragraphSpacing: paragraphSpacing, pageSize: size
            )
            next.pageLayout = ChapterPageLayout(paragraphs: next.text.components(separatedBy: "\n"), pages: nextPages)
            nextChapterPreview = next
        }
        if var prev = prevChapterPreview {
            let prevPages = ChapterPaginator.paginate(
                text: prev.text, font: font, lineSpacing: lineSpacing, paragraphSpacing: paragraphSpacing, pageSize: size
            )
            prev.pageLayout = ChapterPageLayout(paragraphs: prev.text.components(separatedBy: "\n"), pages: prevPages)
            prevChapterPreview = prev
        }

        if let offset = pendingResumeCharacterOffset {
            pendingResumeCharacterOffset = nil
            currentPageIndexInChapter = newLayout.pages.firstIndex { $0.location + $0.length > offset } ?? 0
        }
    }

    /// Persists the current page's starting character offset (a real `NSRange.location` from
    /// `ChapterPaginator`'s TextKit measurement, not an approximation) as this chapter's exact resume
    /// position -- called periodically (`scheduleTimer`, already firing every 60s for the eye-care
    /// schedule) and on `.onDisappear`, not on every scroll frame, since writing to disk that often
    /// would be wasteful. Scroll-mode only, matching `currentPageIndexInChapter`'s own scope.
    private func saveReadingProgress() {
        guard !pageTurnStyle.isPaginated, !isLoading, let pageLayout,
              pageLayout.pages.indices.contains(currentPageIndexInChapter) else { return }
        let offset = pageLayout.pages[currentPageIndexInChapter].location
        Task {
            try? await env.shelfStore.updateProgress(
                bookUrl: bookUrl, chapterIndex: chapter.index, chapterTitle: chapter.title, characterOffset: offset
            )
        }
    }

    /// Where reading is in the current chapter: the page's start in scroll mode, the first
    /// paragraph on the page in 翻页 modes.
    private var currentCharacterOffset: Int {
        if !pageTurnStyle.isPaginated, let pageLayout, pageLayout.pages.indices.contains(currentPageIndexInChapter) {
            return pageLayout.pages[currentPageIndexInChapter].location
        }
        return paragraphs.prefix(pagedFirstParagraphIndex).reduce(0) { $0 + ($1 as NSString).length + 1 }
    }

    /// WebDAV 同步阅读进度 (Legado's syncBookProgress): a position saved further on from another
    /// device -- or Legado on the same WebDAV folder -- is taken over, with a note saying so.
    private func pullCloudProgress() async {
        guard let client = WebDAVSettings.progressClient(httpClient: env.httpClient),
              let remote = await ReadingProgressSync.download(client, name: bookTitle, author: bookAuthor ?? ""),
              chapters.indices.contains(remote.durChapterIndex),
              remote.isAhead(ofChapter: currentIndex, offset: currentCharacterOffset) else { return }
        let title = remote.durChapterTitle ?? displayTitle(at: remote.durChapterIndex)
        if remote.durChapterIndex == currentIndex {
            // Same chapter: only scroll mode can move to a position inside it.
            guard !pageTurnStyle.isPaginated, let pageLayout,
                  let page = pageLayout.pages.firstIndex(where: { $0.location + $0.length > remote.durChapterPos }) else { return }
            flingDriver.stop()
            dragOffset = 0
            currentPageIndexInChapter = page
        } else {
            if !pageTurnStyle.isPaginated, remote.durChapterPos > 0 { pendingResumeCharacterOffset = remote.durChapterPos }
            goTo(remote.durChapterIndex)
        }
        showToast("已同步云端进度：\(title)")
    }

    /// Uploads where reading is now (leaving the reader, app to the background) for a book on the
    /// shelf; skipped when that exact position already went up.
    private func pushCloudProgress() {
        guard isBookInShelf, !isLoading, !text.isEmpty, chapters.indices.contains(currentIndex) else { return }
        let offset = currentCharacterOffset
        let key = "\(currentIndex):\(offset)"
        guard key != lastUploadedProgress else { return }
        lastUploadedProgress = key
        ReadingProgressCloud.upload(
            WebDAVBookProgress(
                name: bookTitle, author: bookAuthor ?? "", chapterIndex: currentIndex, characterOffset: offset,
                chapterTitle: chapter.title, at: Date()
            ),
            httpClient: env.httpClient
        )
    }

    /// Fires a best-effort background fetch for the next `prefetchChapterCount` chapters so tapping
    /// "下一章" is usually an instant cache hit instead of a network wait -- the single most common
    /// action in a reading session, and previously always a fresh network round-trip no matter how
    /// predictable "the next chapter" is. Silent on failure/skip (a miss just falls back to `load()`'s
    /// own normal network fetch, exactly like before this existed).
    private func prefetchUpcomingChapters() {
        guard prefetchChapterCount > 0 else { return }
        prefetchChapters(in: (currentIndex + 1)..<(currentIndex + 1 + prefetchChapterCount))
    }

    /// Backward mirror of `prefetchUpcomingChapters` -- confirmed against Legado_Max's own
    /// `ReadBook.preDownload`, which warms raw chapter text on *both* sides of the resident reading
    /// window (`backwardPreDownloadNum`, not just `preDownloadNum`), not only forward. Without this,
    /// scrolling/paging backward past `prevChapterPreview`'s own one-chapter buffer (re-reading, or
    /// just continuing a backward scroll) always hit the network fresh, unlike continuing forward.
    /// Closest chapter first (`currentIndex - 1`, then `- 2`, ...) -- the reverse of
    /// `prefetchUpcomingChapters`'s naturally-ascending order, since naively walking this range
    /// ascending would fetch the *farthest* backward chapter first and the nearest (most likely to
    /// actually be needed next) last.
    private func prefetchPreviousChapters() {
        guard backwardPrefetchChapterCount > 0 else { return }
        let lowerBound = max(0, currentIndex - backwardPrefetchChapterCount)
        prefetchChapters(in: lowerBound..<currentIndex, closestFirst: true)
    }

    /// Shared driver behind `prefetchUpcomingChapters`/`prefetchPreviousChapters` -- re-checks
    /// `chapters.indices` inside the loop rather than trusting `indices` as computed, since 换源 can
    /// shrink `chapters` out from under an in-flight prefetch if the user switches source mid-fetch.
    /// Throttled to match Legado_Max's own `ReadBook.downloadIndex`: a `PRE_DOWNLOAD_DELAY_MS` (1s)
    /// pacing delay before each network fetch a cache-miss actually needs (no delay for a cache hit,
    /// same as Legado skipping `downloadIndex` entirely for an already-downloaded chapter), plus
    /// `prefetchLimiter` capping how many of those fetches run at once across both this loop and its
    /// forward/backward counterpart -- without it, jumping several chapters in a row (each firing its
    /// own forward+backward prefetch pair) could pile up many simultaneous requests against a book
    /// source's server instead of a bounded, gentle trickle.
    private func prefetchChapters(in indices: Range<Int>, closestFirst: Bool = false) {
        guard !indices.isEmpty else { return }
        let orderedIndices = closestFirst ? Array(indices.reversed()) : Array(indices)
        Task {
            for index in orderedIndices {
                guard chapters.indices.contains(index) else { continue }
                if (try? await env.chapterCacheStore.chapter(bookUrl: bookUrl, index: index)) != nil { continue }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await prefetchLimiter.acquire()
                if let content = try? await ContentService.fetchContent(
                    source: source, chapter: chapters[index], httpClient: env.httpClient,
                    nextChapterUrl: chapters.indices.contains(index + 1) ? chapters[index + 1].url : nil
                ) {
                    try? await env.chapterCacheStore.save(bookUrl: bookUrl, index: index, content: content)
                }
                await prefetchLimiter.release()
            }
        }
    }

    /// One bookmark per (book, chapter) at most -- the button is a simple toggle, not a "add
    /// another one here" action (see `Bookmark.characterOffset`'s doc comment for why that's a
    /// deliberately separate, larger feature this doesn't attempt). In `.scroll` mode, captures the
    /// exact character offset of whatever page is currently showing -- the same value
    /// `saveReadingProgress` computes -- so jumping back to this bookmark later (via
    /// `BookmarkListView`'s `BookOpenerView`, or the in-reader 书签 tab's `onSelectChapter`) lands
    /// on the actual spot, not just the chapter's first page. `nil` in paginated mode, which has no
    /// equivalent character-offset exposed back to this function.
    private func toggleBookmark() async {
        if isCurrentChapterBookmarked {
            try? await env.bookmarkStore.remove(bookIdentifier: bookUrl, chapterIndex: chapter.index)
            isCurrentChapterBookmarked = false
        } else {
            let offset: Int? = {
                guard !pageTurnStyle.isPaginated, let pageLayout,
                      pageLayout.pages.indices.contains(currentPageIndexInChapter) else { return nil }
                return pageLayout.pages[currentPageIndexInChapter].location
            }()
            let excerpt: String? = {
                guard !pageTurnStyle.isPaginated, let pageLayout else { return nil }
                let chunks = pageLayout.visibleChunks(forPage: currentPageIndexInChapter)
                guard let firstNonBlank = chunks.first(where: {
                    !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }) else { return nil }
                return Bookmark.makeExcerpt(from: firstNonBlank.text)
            }()
            let bookmark = Bookmark(
                isLocal: false, bookSourceUrl: source.bookSourceUrl, bookIdentifier: bookUrl,
                tocUrl: tocUrl, bookTitle: bookTitle, chapterIndex: chapter.index, chapterTitle: chapter.title,
                characterOffset: offset, excerpt: excerpt
            )
            try? await env.bookmarkStore.add(bookmark)
            isCurrentChapterBookmarked = true
        }
    }
}

/// A counting semaphore for `async`/`await` code -- mirrors Legado_Max's own
/// `ReadBook.preDownloadSemaphore` (`kotlinx.coroutines.sync.Semaphore(PRE_DOWNLOAD_CONCURRENCY)`),
/// which Swift Concurrency has no direct standard-library equivalent for. `acquire()` returns
/// immediately while under `limit`; once at capacity, callers suspend on a FIFO queue of
/// continuations and are resumed one at a time as `release()` is called, so no acquired permit is
/// ever handed out beyond `limit` concurrently.
private actor PrefetchLimiter {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
        active += 1
    }

    func release() {
        active -= 1
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        }
    }
}

/// What the 选择文字 sheet shows.
private struct TextSelectionContext: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    let selection: NSRange
    /// The pressed paragraph when it belongs to the current chapter (朗读 starts there).
    let paragraphIndex: Int?
}
