import XCTest
@testable import WebBookOrchestrator

/// Local-only: runs the detector over real pages saved by a helper script, when
/// WEBBOOK_FIXTURES points at them. Skipped everywhere else.
final class WebBookRealPagesProbe: XCTestCase {
    func testRealPages() throws {
        guard let dir = ProcessInfo.processInfo.environment["WEBBOOK_FIXTURES"] else { throw XCTSkip("no fixtures") }
        let index = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dir + "/index.json"))) as! [[String: String]]
        var report: [[String: Any]] = []
        for entry in index {
            let html = try String(contentsOfFile: dir + "/" + entry["file"]!, encoding: .utf8)
            let url = entry["url"]!
            var row: [String: Any] = ["site": entry["site"]!, "url": url]
            switch entry["kind"] ?? "book" {
            case "content":
                let page = WebBookDetector.contentPage(html: html, baseURL: url)
                row["title"] = page.title ?? ""
                row["chars"] = page.text.count
                row["head"] = String(page.text.prefix(120))
                row["tail"] = String(page.text.suffix(80))
                row["next"] = page.nextPageURL ?? ""
            default:
                row["kind"] = "\(WebBookDetector.classify(html: html, url: url))"
                let details = WebBookDetector.bookDetails(html: html, baseURL: url)
                row["name"] = details.name ?? ""
                row["author"] = details.author ?? ""
                row["toc"] = details.tocUrl
                let toc = WebBookDetector.tocPage(html: html, baseURL: url)
                row["chapters"] = toc.chapters.count
                row["first"] = toc.chapters.prefix(2).map { $0.title + " " + $0.url }
                row["last"] = toc.chapters.last.map { $0.title } ?? ""
                row["tocNext"] = toc.nextPageURL ?? ""
            }
            report.append(row)
        }
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted])
        try data.write(to: URL(fileURLWithPath: dir + "/report.json"))
    }
}
