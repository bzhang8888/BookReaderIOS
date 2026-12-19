import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import BookSourceModel
import RuleEngine
import NetworkClient
import WebBookOrchestrator

// Usage: SourceSurvey <outDir> <file1.json> [file2.json ...]
//   env SURVEY_CONCURRENCY (default 24), SURVEY_TIMEOUT seconds per source (default 90),
//   SURVEY_LIMIT (only check the first N compatible sources, for trial runs).
//
// Writes into outDir:
//   unique.json    every distinct source (original JSON objects, untouched), deduped by bookSourceUrl
//   results.jsonl  one line per source: capability issues and/or each pipeline stage's result
//
// The check is SourceValidationService at depth .content — the same search → detail → toc →
// content walk as the app's 书源校验 — with keyword "我的", retrying "斗罗大陆" when the search
// itself comes back empty.

struct Entry {
    var raw: [String: Any]
    var source: BookSource
    var file: String
}

func log(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

let args = CommandLine.arguments

// MARK: trace mode
// SourceSurvey --trace <urls.txt> <file1.json> [file2.json ...]
// Runs each source whose bookSourceUrl is listed in urls.txt (one per line) and prints every HTTP
// request with the start of its response, then each stage's result -- for working out why a
// source's detail, toc or content comes back empty. Sources run concurrently (SURVEY_CONCURRENCY)
// but each one's log is printed in one piece once it finishes.

final class TraceLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
}

struct TracingClient: HTTPClient {
    let inner: HTTPClient
    let log: TraceLog
    func fetch(_ request: HTTPRequest) async throws -> HTTPResponse {
        log.add("  → \(request.method) \(request.url)")
        if let body = request.body, let text = String(data: body, encoding: .utf8) { log.add("    body: \(text.prefix(300))") }
        do {
            let response = try await inner.fetch(request)
            let limit = Int(ProcessInfo.processInfo.environment["TRACE_CHARS"] ?? "") ?? 1500
            let snippet = response.body.replacingOccurrences(of: "\n", with: " ").prefix(limit)
            log.add("  ← \(response.statusCode) \(response.finalURL) (\(response.body.count) chars)\n    \(snippet)")
            return response
        } catch {
            log.add("  ✗ \(error)")
            throw error
        }
    }
}

if args.count >= 4, args[1] == "--trace" {
    let wanted = Set((try? String(contentsOfFile: args[2], encoding: .utf8))?
        .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? [])
    var sources: [BookSource] = []
    var seen = Set<String>()
    for path in args.dropFirst(3) {
        guard let data = FileManager.default.contents(atPath: path),
              let objects = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
        for raw in objects {
            guard let objectData = try? JSONSerialization.data(withJSONObject: raw),
                  let source = try? JSONDecoder().decode(BookSource.self, from: objectData) else { continue }
            let key = source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            if wanted.contains(key), seen.insert(key).inserted { sources.append(source) }
        }
    }
    print("tracing \(sources.count) of \(wanted.count) listed sources")
    let inner = URLSessionHTTPClient()
    let width = Int(ProcessInfo.processInfo.environment["SURVEY_CONCURRENCY"] ?? "") ?? 12
    await withTaskGroup(of: String.self) { group in
        var iterator = sources.makeIterator()
        func addNext() {
            guard let source = iterator.next() else { return }
            group.addTask {
                let log = TraceLog()
                log.add("\n========== \(source.bookSourceName) | \(source.bookSourceUrl)")
                let client = TracingClient(inner: inner, log: log)
                for keyword in ["我的", "斗罗大陆"] {
                    var outcome: SourceValidationOutcome?
                    for await o in SourceValidationService.validate(sources: [source], keyword: keyword, depth: .content, httpClient: client) { outcome = o }
                    let stages = outcome?.stageResults ?? []
                    for stage in stages { log.add("  [\(stage.stage.displayName)] \(stage.success ? "OK" : "FAIL") \(stage.detail.prefix(400))") }
                    if let search = stages.first(where: { $0.stage == .search }), !search.success, search.detail.hasPrefix("0 ") { continue }
                    break
                }
                return log.text
            }
        }
        for _ in 0..<width { addNext() }
        while let text = await group.next() {
            print(text)
            addNext()
        }
    }
    exit(0)
}
guard args.count >= 3 else {
    log("usage: SourceSurvey <outDir> <file.json>...")
    exit(2)
}
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let env = ProcessInfo.processInfo.environment
let concurrency = Int(env["SURVEY_CONCURRENCY"] ?? "") ?? 24
let perSourceTimeout = Double(env["SURVEY_TIMEOUT"] ?? "") ?? 90
let limit = Int(env["SURVEY_LIMIT"] ?? "")

// MARK: load + dedupe

func lastUpdate(_ raw: [String: Any]) -> Double {
    if let n = raw["lastUpdateTime"] as? NSNumber { return n.doubleValue }
    if let s = raw["lastUpdateTime"] as? String, let d = Double(s) { return d }
    return 0
}

var byUrl: [String: Entry] = [:]
var order: [String] = []
var decodeFailures = 0
for path in args.dropFirst(2) {
    let fileName = URL(fileURLWithPath: path).lastPathComponent
    guard let data = FileManager.default.contents(atPath: path),
          let json = try? JSONSerialization.jsonObject(with: data) else {
        log("skip unreadable file \(path)")
        continue
    }
    let objects: [[String: Any]] = (json as? [[String: Any]]) ?? ((json as? [String: Any]).map { [$0] } ?? [])
    var fileCount = 0
    for raw in objects {
        guard let objectData = try? JSONSerialization.data(withJSONObject: raw),
              let source = try? JSONDecoder().decode(BookSource.self, from: objectData) else {
            decodeFailures += 1
            continue
        }
        let key = source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { continue }
        fileCount += 1
        if let existing = byUrl[key] {
            if lastUpdate(raw) > lastUpdate(existing.raw) {
                byUrl[key] = Entry(raw: raw, source: source, file: fileName)
            }
        } else {
            byUrl[key] = Entry(raw: raw, source: source, file: fileName)
            order.append(key)
        }
    }
    log("\(fileName): \(objects.count) objects, \(fileCount) decoded")
}
let entries = order.compactMap { byUrl[$0] }
log("unique sources: \(entries.count), decode failures: \(decodeFailures)")

let uniqueData = try JSONSerialization.data(withJSONObject: entries.map(\.raw), options: [])
try uniqueData.write(to: outDir.appendingPathComponent("unique.json"))

// MARK: capability filter

let resultsURL = outDir.appendingPathComponent("results.jsonl")
FileManager.default.createFile(atPath: resultsURL.path, contents: nil)
let resultsHandle = try FileHandle(forWritingTo: resultsURL)

func writeLine(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
    resultsHandle.write(data)
    resultsHandle.write(Data("\n".utf8))
}

var toCheck: [Entry] = []
for entry in entries {
    let report = CapabilityScanner.scan(entry.source)
    if report.isFullyCompatible {
        toCheck.append(entry)
    } else {
        writeLine([
            "url": entry.source.bookSourceUrl, "name": entry.source.bookSourceName,
            "type": entry.source.bookSourceType, "file": entry.file, "compatible": false,
            "issues": report.issues.prefix(5).map { "\($0.field): \($0.reason)" }
        ])
    }
}
if let limit { toCheck = Array(toCheck.prefix(limit)) }
log("compatible (will check live): \(toCheck.count)")

// MARK: live check

let client = URLSessionHTTPClient()

func validate(_ source: BookSource, keyword: String) async -> SourceValidationOutcome? {
    for await outcome in SourceValidationService.validate(sources: [source], keyword: keyword, depth: .content, httpClient: client) {
        return outcome
    }
    return nil
}

func checkWithTimeout(_ source: BookSource) async -> (SourceValidationOutcome?, String) {
    await withTaskGroup(of: (SourceValidationOutcome?, String)?.self) { group in
        group.addTask {
            var keyword = "我的"
            var outcome = await validate(source, keyword: keyword)
            let search = outcome?.stageResults.first { $0.stage == .search }
            if let search, !search.success, search.detail.hasPrefix("0 ") {
                keyword = "斗罗大陆"
                outcome = await validate(source, keyword: keyword)
            }
            return (outcome, keyword)
        }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(perSourceTimeout * 1_000_000_000))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first ?? (nil, "timeout")
    }
}

let started = Date()
var done = 0
var passed = 0
await withTaskGroup(of: (Entry, SourceValidationOutcome?, String, Int).self) { group in
    var iterator = toCheck.makeIterator()
    func addNext() {
        guard let entry = iterator.next() else { return }
        group.addTask {
            let t0 = Date()
            let (outcome, keyword) = await checkWithTimeout(entry.source)
            return (entry, outcome, keyword, Int(Date().timeIntervalSince(t0) * 1000))
        }
    }
    for _ in 0..<concurrency { addNext() }
    while let (entry, outcome, keyword, ms) = await group.next() {
        done += 1
        let stages = outcome?.stageResults ?? []
        let core: [SourceValidationStage] = [.domain, .search, .detail, .toc, .content]
        let ok = core.allSatisfy { stage in stages.contains { $0.stage == stage && $0.success } }
        if ok { passed += 1 }
        writeLine([
            "url": entry.source.bookSourceUrl, "name": entry.source.bookSourceName,
            "type": entry.source.bookSourceType, "file": entry.file, "compatible": true,
            "ok": ok, "timeout": outcome == nil, "keyword": keyword, "ms": ms,
            "stages": stages.map { ["stage": $0.stage.displayName, "success": $0.success, "detail": String($0.detail.prefix(200))] }
        ])
        if done % 25 == 0 || done == toCheck.count {
            log("checked \(done)/\(toCheck.count), passed \(passed), \(Int(Date().timeIntervalSince(started)))s")
        }
        addNext()
    }
}
try resultsHandle.close()
log("done: \(passed) passed of \(toCheck.count) checked")
