import Foundation
import PDFKit
import NetworkClient
import WebBookOrchestrator

enum LocalImportError: LocalizedError {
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

/// TXT / EPUB / PDF bytes → title + chapters, shared by the Files-picker import
/// (`LocalBookListView`) and WebDAV import (`WebDAVBookImportView`).
enum LocalImportParser {
    static let supportedExtensions: Set<String> = ["txt", "epub", "pdf"]

    static func isSupported(fileName: String) -> Bool {
        supportedExtensions.contains((fileName as NSString).pathExtension.lowercased())
    }

    /// EPUB/PDF parsing is CPU-heavy for a full novel (unzip + parse hundreds of XHTML files, or
    /// pull text out of every PDF page), so it runs in a detached task off the main actor. TXT
    /// stays inline -- decoding + regex splitting was always fast enough there. `charset` nil means
    /// auto-detect. `rawText` is returned for TXT only (the import preview re-splits it).
    static func parse(
        data: Data, fileExtension: String, fileTitle: String, splitRules: [String], charset: String?
    ) async throws -> (title: String, chapters: [TxtChapterSplitter.Chapter], rawText: String?) {
        switch fileExtension.lowercased() {
        case "epub":
            let book = try await Task.detached(priority: .userInitiated) { try EpubImporter.parse(data) }.value
            let title = book.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (title.isEmpty ? fileTitle : title, book.chapters, nil)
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
            let text = charset == nil
                ? CharsetDetector.decodeAutodetectingBytes(data)
                : CharsetDetector.decode(data, charset: charset)
            return (fileTitle, TxtChapterSplitter.splitTryingRules(text, rules: splitRules, fallbackTitle: fileTitle), text)
        }
    }
}
