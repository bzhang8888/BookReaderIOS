import SwiftUI
import UniformTypeIdentifiers
import PDFKit
import BookSourceModel
import NetworkClient
import WebBookOrchestrator
import Persistence

/// Local .txt import (Phase 16) -- kept as its own screen reachable from the shelf's toolbar
/// rather than merged into `ShelfView`'s list, since `ShelfBook` assumes a network book source
/// (non-optional bookSourceUrl/bookUrl/tocUrl) that a local file simply doesn't have.
struct LocalBookListView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var books: [LocalBook] = []
    @State private var isImporterPresented = false
    @State private var errorMessage: String?
    @State private var isImporting = false
    @State private var exportURL: URL?
    @State private var isShowingExportSheet = false
    @State private var exportTarget: LocalBook?
    @State private var pendingImport: PendingLocalImport?
    @State private var previewSplitRules: [TxtSplitRule] = []
    @AppStorage(LocalImportSettings.splitLongChaptersKey) private var splitLongChapters = false
    @AppStorage(ReaderSettingsKey.localImportCharset) private var localImportCharset: LocalImportCharset = .auto

    var body: some View {
        List {
            if books.isEmpty {
                ContentUnavailableView(
                    "还没有本地书籍", systemImage: "doc.text", description: Text("点右上角 + 导入 .txt / .epub / .pdf 文件")
                )
            }
            ForEach(books) { book in
                NavigationLink {
                    LocalReaderView(book: book)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.title).font(.headline)
                        Text("共 \(book.chapters.count) 章")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let index = book.lastReadChapterIndex, book.chapters.indices.contains(index) {
                            Text("上次读到: \(book.chapters[index].title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .swipeActions(edge: .leading) {
                    Button {
                        exportTarget = book
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                    .tint(.blue)
                }
            }
            .onDelete(perform: delete)
        }
        .navigationTitle("本地书籍")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isImporterPresented = true
                } label: {
                    if isImporting {
                        ProgressView()
                    } else {
                        Label("导入", systemImage: "plus")
                    }
                }
                .disabled(isImporting)
            }
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    WebDAVBookImportView()
                } label: {
                    Label("WebDAV 导入", systemImage: "externaldrive")
                }
            }
            // Confirmed against Legado_Max's own per-book 编码 setting -- this app's storage model
            // can only apply a charset choice *at* import time (see `LocalImportCharset`'s doc
            // comment for why), so the control lives right next to the import buttons rather than
            // in a separate settings screen, to stay discoverable exactly where it matters.
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("导入编码", selection: $localImportCharset) {
                        ForEach(LocalImportCharset.allCases) { charset in
                            Text(charset.displayName).tag(charset)
                        }
                    }
                } label: {
                    Label("导入编码: \(localImportCharset.displayName)", systemImage: "textformat")
                }
            }
        }
        .fileImporter(
            isPresented: $isImporterPresented, allowedContentTypes: [.plainText, .epub, .pdf], allowsMultipleSelection: true
        ) { result in
            Task { await handleImport(result) }
        }
        .alert("导入失败", isPresented: .constant(errorMessage != nil)) {
            Button("好") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(isPresented: $isShowingExportSheet) {
            if let exportURL {
                ShareSheet(items: [exportURL])
            }
        }
        .sheet(item: $pendingImport) { pending in
            LocalImportPreviewView(
                pending: pending, splitRules: previewSplitRules, existingTitles: Set(books.map(\.title))
            ) { title, chapters in
                do {
                    try await saveImported(title: title, chapters: chapters)
                } catch {
                    errorMessage = error.localizedDescription
                }
                await reload()
            }
        }
        .confirmationDialog(
            "导出格式", isPresented: Binding(get: { exportTarget != nil }, set: { if !$0 { exportTarget = nil } }),
            presenting: exportTarget
        ) { book in
            Button("导出为 TXT") { exportTxt(book) }
            Button("导出为 EPUB") { exportEpub(book) }
            Button("取消", role: .cancel) {}
        }
        .task { await reload() }
    }

    /// All of a local book's chapters are already in memory (no network/cache round-trip needed,
    /// unlike a network book's export), so this can write the temp file synchronously right away.
    private func exportTxt(_ book: LocalBook) {
        let combined = TxtExporter.combine(
            bookTitle: book.title, chapters: book.chapters.map { (title: $0.title, text: $0.text) }
        )
        let fileName = TxtExporter.sanitizedFileName(book.title)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(fileName).txt")
        guard (try? combined.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        exportURL = url
        isShowingExportSheet = true
    }

    /// A local book has no author metadata (`LocalBook` doesn't track one -- plain .txt imports never
    /// had a reliable way to extract it), so the EPUB's `dc:creator` falls back to "佚名" (see
    /// `EpubExporter`'s own default for a nil author).
    private func exportEpub(_ book: LocalBook) {
        let data = EpubExporter.build(
            bookTitle: book.title, author: nil, chapters: book.chapters.map { (title: $0.title, text: $0.text) }
        )
        let fileName = TxtExporter.sanitizedFileName(book.title)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(fileName).epub")
        guard (try? data.write(to: url)) != nil else { return }
        exportURL = url
        isShowingExportSheet = true
    }

    private func reload() async {
        let all = (try? await env.localBookStore.all()) ?? []
        books = all.sorted { ($0.lastReadAt ?? $0.addedAt) > ($1.lastReadAt ?? $1.addedAt) }
    }

    private enum LocalImportError: LocalizedError {
        case emptyFile
        case unreadablePDF
        case lockedPDF
        case scannedPDF

        var errorDescription: String? {
            switch self {
            case .emptyFile: return "这个文件看起来是空的"
            case .unreadablePDF: return "无法打开这个 PDF 文件"
            case .lockedPDF: return "这个 PDF 有密码保护，无法导入"
            case .scannedPDF: return "这个 PDF 没有可提取的文字（可能是扫描版，只有图片）"
            }
        }
    }

    /// Legado's `importFiles(uris: List<Uri>)` imports many files in one picker round-trip with
    /// per-file error isolation -- one bad file (empty, unreadable) doesn't abort the rest of the
    /// batch. Matched here: each URL gets its own do/catch, failures are collected and reported
    /// together after the whole batch finishes rather than stopping at the first error.
    private func handleImport(_ result: Result<[URL], Error>) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let urls = try result.get()
            // A single file gets the preview screen; a multi-file batch imports straight away
            // (previewing each one in turn would turn one picker action into N confirmations).
            if urls.count == 1, let url = urls.first {
                do {
                    previewSplitRules = (try? await env.txtSplitRuleStore.enabled()) ?? []
                    pendingImport = try await loadImport(url)
                } catch {
                    errorMessage = "\(url.lastPathComponent): \(error.localizedDescription)"
                }
                return
            }
            var failures: [String] = []
            for url in urls {
                do {
                    try await importSingleFile(url)
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            await reload()
            if !failures.isEmpty {
                errorMessage = failures.joined(separator: "\n")
            }
        } catch {
            errorMessage = "\(error)"
        }
    }

    /// Dedups by title (derived from the filename, same as Legado): re-importing a file that
    /// matches an already-shelved book updates that book's content in place, rather than the old
    /// always-`add` behavior which silently produced a second, fully duplicate entry with orphaned
    /// bookmarks still pointing at the abandoned original.
    private func importSingleFile(_ url: URL) async throws {
        let pending = try await loadImport(url)
        let chapters = splitLongChapters ? LongChapterSplitter.split(pending.chapters) : pending.chapters
        try await saveImported(title: pending.title, chapters: chapters)
    }

    /// Reads and parses a picked file without saving anything -- the preview screen shows this,
    /// and batch import saves it directly.
    private func loadImport(_ url: URL) async throws -> PendingLocalImport {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let fileTitle = url.deletingPathExtension().lastPathComponent
        let fileExtension = url.pathExtension.lowercased()
        let patterns = ((try? await env.txtSplitRuleStore.enabled()) ?? []).map(\.pattern)
        let parsed = try await parseImportedFile(
            data: data, fileExtension: fileExtension, fileTitle: fileTitle, splitRules: patterns
        )
        guard !parsed.chapters.isEmpty else { throw LocalImportError.emptyFile }
        return PendingLocalImport(
            title: parsed.title, chapters: parsed.chapters,
            formatLabel: fileExtension.isEmpty ? "TXT" : fileExtension.uppercased(), rawText: parsed.rawText
        )
    }

    private func saveImported(title: String, chapters split: [TxtChapterSplitter.Chapter]) async throws {
        let chapters = split.map { LocalChapter(title: $0.title, text: $0.text) }
        if let existing = books.first(where: { $0.title == title }) {
            try await env.localBookStore.replaceContent(id: existing.id, title: title, chapters: chapters)
        } else {
            try await env.localBookStore.add(LocalBook(title: title, chapters: chapters))
        }
    }

    /// EPUB/PDF parsing is CPU-heavy for a full novel (unzip + parse hundreds of XHTML files, or
    /// pull text out of every PDF page), so it runs in a detached task off the main actor rather
    /// than freezing the list while it works. TXT stays inline -- decoding + regex splitting was
    /// always fast enough there.
    private func parseImportedFile(
        data: Data, fileExtension: String, fileTitle: String, splitRules: [String]
    ) async throws -> (title: String, chapters: [TxtChapterSplitter.Chapter], rawText: String?) {
        switch fileExtension {
        case "epub":
            let book = try await Task.detached(priority: .userInitiated) { try EpubImporter.parse(data) }.value
            let title = book.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (title?.isEmpty == false ? title! : fileTitle, book.chapters, nil)
        case "pdf":
            let pageTexts = try await Task.detached(priority: .userInitiated) { () throws -> [String] in
                guard let document = PDFDocument(data: data) else { throw LocalImportError.unreadablePDF }
                guard !document.isLocked else { throw LocalImportError.lockedPDF }
                return (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
            }.value
            let chapters = PdfTextChapterizer.chapters(pageTexts: pageTexts, rules: splitRules, fallbackTitle: fileTitle)
            guard !chapters.isEmpty else { throw LocalImportError.scannedPDF }
            // PDF title metadata is too often junk ("Microsoft Word - draft3.doc") to trust over
            // the filename the user actually sees.
            return (fileTitle, chapters, nil)
        default:
            let text = localImportCharset == .auto
                ? CharsetDetector.decodeAutodetectingBytes(data)
                : CharsetDetector.decode(data, charset: localImportCharset.charsetIdentifier)
            return (fileTitle, TxtChapterSplitter.splitTryingRules(text, rules: splitRules, fallbackTitle: fileTitle), text)
        }
    }

    private func delete(at offsets: IndexSet) {
        let toDelete = offsets.map { books[$0] }
        Task {
            for book in toDelete {
                try? await env.localBookStore.remove(id: book.id)
            }
            await reload()
        }
    }
}
