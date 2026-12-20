import SwiftUI
import BookSourceModel
import WebBookOrchestrator
import Persistence

/// CI only (`-uiTestingScreen onlineReader`): the online reader on a made-up book whose chapters are
/// already in the chapter cache, plus a saved 划线, so opening it runs the same code a real book does
/// (插图 line, 划线, 页眉页脚, 阅读时长 ...) without any network.
struct UITestingOnlineReader: View {
    static let bookUrl = "https://uitest.invalid/book/1"

    @EnvironmentObject private var env: AppEnvironment
    @State private var isReady = false

    private let source = BookSource(bookSourceUrl: "https://uitest.invalid", bookSourceName: "测试书源")
    private let chapters = [
        BookChapter(index: 0, title: "第一章 雾中", url: "https://uitest.invalid/c/1"),
        BookChapter(index: 1, title: "第二章 灯塔", url: "https://uitest.invalid/c/2"),
    ]

    var body: some View {
        Group {
            if isReady {
                ReaderView(
                    source: source, bookUrl: Self.bookUrl, tocUrl: Self.bookUrl, chapters: chapters,
                    currentIndex: 0, bookTitle: "测试之书", bookAuthor: "测试作者", syncsCloudProgress: true
                )
            } else {
                ProgressView()
            }
        }
        .task {
            let first = (1...40).map { "　　第一章的第\($0)段，用来检查在线阅读页打开、分页和划线是否正常。雾气从海面上慢慢升起。" }
            var lines = first
            lines.insert(ChapterImage.line(url: "https://uitest.invalid/pic/1.jpg"), at: 3)
            try? await env.chapterCacheStore.save(
                bookUrl: Self.bookUrl, index: 0, content: ChapterContent(text: lines.joined(separator: "\n"))
            )
            try? await env.chapterCacheStore.save(
                bookUrl: Self.bookUrl, index: 1, content: ChapterContent(text: "　　第二章只有一段。")
            )
            let text = lines.joined(separator: "\n")
            let target = "雾气从海面上慢慢升起"
            let offset = (text as NSString).range(of: target).location
            try? await env.annotationStore.save(TextAnnotation(
                id: "uitest-annotation", bookKey: Self.bookUrl, bookTitle: "测试之书", bookAuthor: "测试作者",
                chapterIndex: 0, chapterTitle: "第一章 雾中", startOffset: offset, text: target, note: "测试笔记"
            ))
            isReady = true
        }
    }
}
