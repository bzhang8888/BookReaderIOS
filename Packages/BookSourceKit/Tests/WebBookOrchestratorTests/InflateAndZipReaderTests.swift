import XCTest
@testable import WebBookOrchestrator

final class InflateAndZipReaderTests: XCTestCase {
    /// Same text `gen.py` compressed for `dynamicTextCompressed` -- rebuilt here rather than embedded
    /// so the fixture stays small.
    private let dynamicText: String = "第一章 少年\n"
        + String(repeating: "他走进了那座古老的城，城里的人都在说着同样的话。", count: 40)
        + String(repeating: "\nThe quick brown fox jumps over the lazy dog. ", count: 30)

    private func b64(_ s: String) -> Data { Data(base64Encoded: s)! }

    // MARK: - Inflate

    func testInflatesFixedHuffmanBlock() throws {
        let out = try Inflate.inflate(b64(InflateFixtures.shortFixedCompressed))
        XCTAssertEqual(out, b64(InflateFixtures.shortFixedPlain))
        XCTAssertEqual(String(data: out, encoding: .utf8), "hello hello hello world")
    }

    func testInflatesDynamicHuffmanBlockWithBackReferences() throws {
        let out = try Inflate.inflate(b64(InflateFixtures.dynamicTextCompressed))
        XCTAssertEqual(String(data: out, encoding: .utf8), dynamicText)
    }

    func testInflatesStoredBlock() throws {
        let out = try Inflate.inflate(b64(InflateFixtures.storedCompressed))
        XCTAssertEqual(out, b64(InflateFixtures.storedPlain))
    }

    func testInflatesEmptyStream() throws {
        XCTAssertEqual(try Inflate.inflate(b64(InflateFixtures.emptyCompressed)), Data())
    }

    func testTruncatedStreamThrowsInsteadOfCrashing() {
        let full = b64(InflateFixtures.dynamicTextCompressed)
        XCTAssertThrowsError(try Inflate.inflate(full.prefix(full.count / 2)))
    }

    func testInvalidBlockTypeThrows() {
        // First byte 0b111: final block, type 3 (reserved).
        XCTAssertThrowsError(try Inflate.inflate(Data([0x07, 0x00]))) { error in
            XCTAssertEqual(error as? Inflate.InflateError, .invalidBlockType)
        }
    }

    // MARK: - ZipReader

    func testReadsDeflatedAndStoredEntriesWithUTF8Names() throws {
        let zip = try ZipReader(data: b64(InflateFixtures.zipArchive))
        XCTAssertEqual(zip.entries.map(\.name), ["mimetype", "OEBPS/第一章.xhtml", "OEBPS/small.txt"])
        XCTAssertEqual(String(data: try zip.data(for: "mimetype"), encoding: .utf8), "application/epub+zip")
        XCTAssertEqual(String(data: try zip.data(for: "OEBPS/第一章.xhtml"), encoding: .utf8), dynamicText)
        XCTAssertEqual(String(data: try zip.data(for: "OEBPS/small.txt"), encoding: .utf8), "abc")
    }

    func testLookupFallsBackToCaseInsensitiveMatch() throws {
        let zip = try ZipReader(data: b64(InflateFixtures.zipArchive))
        XCTAssertEqual(String(data: try zip.data(for: "oebps/SMALL.txt"), encoding: .utf8), "abc")
    }

    func testMissingEntryThrows() throws {
        let zip = try ZipReader(data: b64(InflateFixtures.zipArchive))
        XCTAssertThrowsError(try zip.data(for: "nope.xhtml"))
    }

    func testRoundTripsWhatZipWriterWrites() throws {
        var writer = ZipWriter()
        writer.addEntry(name: "a.txt", data: Data("甲乙丙".utf8))
        writer.addEntry(name: "dir/b.txt", data: Data("second".utf8))
        let zip = try ZipReader(data: writer.finalize())
        XCTAssertEqual(String(data: try zip.data(for: "a.txt"), encoding: .utf8), "甲乙丙")
        XCTAssertEqual(String(data: try zip.data(for: "dir/b.txt"), encoding: .utf8), "second")
    }

    func testNonZipDataThrows() {
        XCTAssertThrowsError(try ZipReader(data: Data("definitely not a zip file at all".utf8)))
    }

    func testCorruptedEntryFailsChecksum() throws {
        var writer = ZipWriter()
        writer.addEntry(name: "a.txt", data: Data("original content".utf8))
        var bytes = [UInt8](writer.finalize())
        // Flip a byte inside the stored file data (local header is 30 bytes + 5-byte name).
        bytes[30 + 5 + 2] ^= 0xFF
        let zip = try ZipReader(data: Data(bytes))
        XCTAssertThrowsError(try zip.data(for: "a.txt")) { error in
            XCTAssertEqual(error as? ZipReader.ZipError, .checksumMismatch(name: "a.txt"))
        }
    }
}
