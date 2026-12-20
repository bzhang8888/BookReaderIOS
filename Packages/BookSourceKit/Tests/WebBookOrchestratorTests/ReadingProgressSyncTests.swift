import XCTest
import NetworkClient
@testable import WebBookOrchestrator

/// A tiny in-memory WebDAV server: PUT needs the parent folder to exist (409 otherwise, like real
/// servers), MKCOL makes it (405 when it's already there), GET / PROPFIND read back.
private actor FakeWebDAVServer: HTTPClient {
    static let base = "https://dav.example.com/dav/"
    private(set) var files: [String: String] = [:]
    private(set) var directories: Set<String> = []
    private(set) var requests: [String] = []

    func seed(_ path: String, _ content: String) {
        files[path] = content
        directories.insert(String(path.split(separator: "/").dropLast().joined(separator: "/")))
    }

    func fetch(_ request: HTTPRequest) async throws -> HTTPResponse {
        let raw = String(request.url.dropFirst(Self.base.count))
        let path = raw.removingPercentEncoding ?? raw
        requests.append("\(request.method) \(path)")
        func reply(_ status: Int, _ body: String = "") -> HTTPResponse {
            HTTPResponse(finalURL: request.url, statusCode: status, body: body)
        }
        let folder = path.hasSuffix("/") ? String(path.dropLast()) : path
        switch request.method {
        case "PUT":
            let parent = path.split(separator: "/").dropLast().joined(separator: "/")
            guard parent.isEmpty || directories.contains(parent) else { return reply(409) }
            files[path] = String(data: request.body ?? Data(), encoding: .utf8)
            return reply(201)
        case "MKCOL":
            guard directories.insert(folder).inserted else { return reply(405) }
            return reply(201)
        case "GET":
            guard let body = files[path] else { return reply(404) }
            return reply(200, body)
        case "PROPFIND":
            guard directories.contains(folder) else { return reply(404) }
            let entries = files.keys.filter { $0.hasPrefix(folder + "/") }.sorted().map { file -> String in
                let href = "/dav/" + (file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file)
                return "<D:response><D:href>\(href)</D:href><D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat></D:response>"
            }
            let own = "<D:response><D:href>/dav/\(folder)/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>"
            return reply(207, "<?xml version=\"1.0\"?><D:multistatus xmlns:D=\"DAV:\">\(own)\(entries.joined())</D:multistatus>")
        default:
            return reply(405)
        }
    }
}

final class ReadingProgressSyncTests: XCTestCase {
    private func client(_ server: FakeWebDAVServer) -> WebDAVClient {
        WebDAVClient(httpClient: server, config: WebDAVConfig(baseURL: FakeWebDAVServer.base, username: "u", password: "p"))
    }

    func testFileNamesMatchLegado() {
        XCTAssertEqual(ReadingProgressSync.fileName(name: "诡秘之主", author: "爱潜水的乌贼"), "诡秘之主_爱潜水的乌贼.json")
        XCTAssertEqual(ReadingProgressSync.fileName(name: "A/B:C*D", author: "x?y\"<>|\\"), "A_B_C_D_x_y_____.json")
        XCTAssertEqual(ReadingProgressSync.fileName(name: "Re 从零 #1", author: ""), "Re 从零 #1_.json", "spaces and # stay as they are")
        XCTAssertEqual(ReadingProgressSync.path(name: "书", author: "人"), "bookProgress/书_人.json")
    }

    func testReadsLegadosJSONAndWritesTheSameFields() throws {
        let legado = #"{"name":"诡秘之主","author":"爱潜水的乌贼","durChapterIndex":12,"durChapterPos":345,"durChapterTime":1766200000000,"durChapterTitle":null}"#
        let progress = try JSONDecoder().decode(WebDAVBookProgress.self, from: Data(legado.utf8))
        XCTAssertEqual(progress.durChapterIndex, 12)
        XCTAssertEqual(progress.durChapterPos, 345)
        XCTAssertEqual(progress.durChapterTime, 1_766_200_000_000)
        XCTAssertNil(progress.durChapterTitle)

        let mine = WebDAVBookProgress(
            name: "书", author: "人", chapterIndex: 3, characterOffset: -5, chapterTitle: "第四章",
            at: Date(timeIntervalSince1970: 1_766_200_000.5)
        )
        XCTAssertEqual(mine.durChapterPos, 0)
        XCTAssertEqual(mine.durChapterTime, 1_766_200_000_500)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(mine)) as? [String: Any]
        XCTAssertEqual(Set(object?.keys ?? [:].keys), ["name", "author", "durChapterIndex", "durChapterPos", "durChapterTime", "durChapterTitle"])
    }

    func testAheadMeansALaterChapterOrFurtherInTheSameOne() {
        let progress = WebDAVBookProgress(name: "", author: "", durChapterIndex: 5, durChapterPos: 100, durChapterTime: 0, durChapterTitle: nil)
        XCTAssertTrue(progress.isAhead(ofChapter: 4, offset: 9_999))
        XCTAssertTrue(progress.isAhead(ofChapter: 5, offset: 99))
        XCTAssertFalse(progress.isAhead(ofChapter: 5, offset: 100))
        XCTAssertFalse(progress.isAhead(ofChapter: 6, offset: 0))
    }

    func testUploadMakesTheFolderOnceAndDownloadReadsItBack() async throws {
        let server = FakeWebDAVServer()
        let dav = client(server)
        let first = WebDAVBookProgress(name: "书", author: "人", durChapterIndex: 1, durChapterPos: 10, durChapterTime: 1, durChapterTitle: "二")
        try await ReadingProgressSync.upload(first, with: dav)
        var second = first
        second.durChapterIndex = 2
        try await ReadingProgressSync.upload(second, with: dav)

        let requests = await server.requests
        XCTAssertEqual(requests, [
            "PUT bookProgress/书_人.json", "MKCOL bookProgress/", "PUT bookProgress/书_人.json",
            "PUT bookProgress/书_人.json",
        ])
        let readBack = await ReadingProgressSync.download(dav, name: "书", author: "人")
        XCTAssertEqual(readBack, second)
        let missing = await ReadingProgressSync.download(dav, name: "别的", author: "人")
        XCTAssertNil(missing)
        await server.seed("bookProgress/坏_人.json", "not json")
        let broken = await ReadingProgressSync.download(dav, name: "坏", author: "人")
        XCTAssertNil(broken)
    }

    func testSyncingEverythingOnlyDownloadsFilesThatExistAndKeepsTheOnesAhead() async throws {
        let server = FakeWebDAVServer()
        let encoder = JSONEncoder()
        func save(_ name: String, chapter: Int, pos: Int) async throws {
            let progress = WebDAVBookProgress(name: name, author: "某", durChapterIndex: chapter, durChapterPos: pos, durChapterTime: 0, durChapterTitle: nil)
            await server.seed(ReadingProgressSync.path(name: name, author: "某"), String(data: try encoder.encode(progress), encoding: .utf8)!)
        }
        try await save("甲", chapter: 9, pos: 0)
        try await save("乙", chapter: 2, pos: 50)
        let books = [
            ProgressSyncBook(key: "a", name: "甲", author: "某", chapterIndex: 3, offset: 0),
            ProgressSyncBook(key: "b", name: "乙", author: "某", chapterIndex: 2, offset: 80),
            ProgressSyncBook(key: "c", name: "丙", author: "某", chapterIndex: 0, offset: 0),
        ]
        let newer = try await ReadingProgressSync.newerProgress(for: books, client: client(server))
        XCTAssertEqual(Array(newer.keys), ["a"])
        XCTAssertEqual(newer["a"]?.durChapterIndex, 9)
        let gets = await server.requests.filter { $0.hasPrefix("GET") }
        XCTAssertEqual(gets.count, 2, "丙 has no file, so it isn't fetched")

        let nothingThere = try await ReadingProgressSync.newerProgress(for: books, client: client(FakeWebDAVServer()))
        XCTAssertTrue(nothingThere.isEmpty, "no bookProgress folder yet")
        let unreachable = WebDAVClient(httpClient: server, config: WebDAVConfig(baseURL: "", username: "", password: ""))
        do {
            _ = try await ReadingProgressSync.newerProgress(for: books, client: unreachable)
            XCTFail("a broken setup is reported, not taken for 'nothing to sync'")
        } catch {}
    }
}
