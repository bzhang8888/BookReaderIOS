import XCTest
import WebBookOrchestrator
@testable import Persistence

final class CoverGalleryGroupStoreTests: XCTestCase {
    private func makeStore() -> CoverGalleryGroupStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BookSourceKitTests-\(UUID().uuidString)")
        return CoverGalleryGroupStore(
            fileURL: dir.appendingPathComponent("cover_gallery_groups.json"),
            imageDirectory: dir.appendingPathComponent("cover_gallery", isDirectory: true)
        )
    }

    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])

    func testStableIndexMatchesLegadosHash() {
        // Reference values computed with Legado's Kotlin algorithm (64-bit wrapping, UTF-16 units).
        XCTAssertEqual(CoverGalleryPicker.stableIndex(key: "g1:0:https://a.com/book/1", size: 7), 0)
        XCTAssertEqual(CoverGalleryPicker.stableIndex(key: "g1:0:default", size: 5), 1)
        XCTAssertEqual(CoverGalleryPicker.stableIndex(key: "组:123:三体", size: 13), 9)
        XCTAssertEqual(CoverGalleryPicker.stableIndex(key: "x", size: 2), 1)
        XCTAssertEqual(CoverGalleryPicker.stableIndex(key: "anything", size: 1), 0)
    }

    func testGroupsImagesAndSingleDefault() async throws {
        let store = makeStore()
        let a = try await store.addGroup(name: " 古风 ")
        let b = try await store.addGroup(name: "")
        try await store.addImage(groupId: a.id, data: png, suggestedName: "封面.png")
        try await store.addImage(groupId: a.id, data: png, suggestedName: "封面.png")

        var groups = try await store.groups()
        XCTAssertEqual(groups.map(\.name), ["古风", "封面图集"])
        XCTAssertEqual(groups[0].images.map(\.fileName), ["封面.png", "封面(1).png"])

        try await store.setDefault(id: a.id, isDefault: true)
        try await store.setDefault(id: b.id, isDefault: true)
        groups = try await store.groups()
        XCTAssertEqual(groups.map(\.isDefault), [false, true])
        // The default group has no images, so there is no pool.
        let emptyPool = await store.defaultPool()
        XCTAssertNil(emptyPool)

        try await store.setDefault(id: a.id, isDefault: true)
        let maybePool = await store.defaultPool()
        let pool = try XCTUnwrap(maybePool)
        XCTAssertEqual(pool.fileURLs.count, 2)
        XCTAssertEqual(pool.cover(for: "book-1"), pool.cover(for: "book-1"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(pool.cover(for: "x")).path))
    }

    func testRerandomizeChangesTheSeedAndDeleteRemovesFiles() async throws {
        let store = makeStore()
        let group = try await store.addGroup(name: "g")
        let added = try await store.addImage(groupId: group.id, data: png, suggestedName: "a.png")
        let image = try XCTUnwrap(added)
        let path = await store.fileURL(for: image).path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        try await store.rerandomize(id: group.id)
        let seed = try await store.groups().first?.randomSeed
        XCTAssertNotEqual(seed, 0)

        try await store.deleteImage(groupId: group.id, imageId: image.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        try await store.addImage(groupId: group.id, data: png, suggestedName: "b.png")
        try await store.deleteGroup(id: group.id)
        let remaining = try await store.groups()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testZipImportFlattensFoldersSkipsNonImagesAndExportRoundTrips() async throws {
        var writer = ZipWriter()
        writer.addEntry(name: "封面集/一.jpg", data: png)
        writer.addEntry(name: "封面集/sub/二.PNG", data: png + Data([9]))
        writer.addEntry(name: "封面集/说明.txt", data: Data("readme".utf8))
        writer.addEntry(name: "__MACOSX/._一.jpg", data: Data([0]))
        writer.addEntry(name: "封面集/", data: Data())
        let store = makeStore()

        let group = try await store.importZip(writer.finalize(), archiveName: "我的封面.zip")
        XCTAssertEqual(group.name, "我的封面")
        XCTAssertEqual(group.images.map(\.fileName), ["一.jpg", "二.PNG"])

        let exported = try ZipReader(data: try await store.exportZip(groupId: group.id))
        XCTAssertEqual(exported.entries.map(\.name), ["一.jpg", "二.PNG"])
        XCTAssertEqual(try exported.data(for: "二.PNG"), png + Data([9]))
    }

    func testZipWithoutImagesAndEmptyExportThrow() async throws {
        var writer = ZipWriter()
        writer.addEntry(name: "a.txt", data: Data("x".utf8))
        let store = makeStore()
        do {
            _ = try await store.importZip(writer.finalize(), archiveName: "a.zip")
            XCTFail("expected noImagesInZip")
        } catch {
            XCTAssertEqual(error as? CoverGalleryGroupStore.GalleryError, .noImagesInZip)
        }
        let empty = try await store.addGroup(name: "空")
        do {
            _ = try await store.exportZip(groupId: empty.id)
            XCTFail("expected emptyGroup")
        } catch {
            XCTAssertEqual(error as? CoverGalleryGroupStore.GalleryError, .emptyGroup)
        }
    }

    func testBackupRestoresIntoAnotherDevicesGallery() async throws {
        let source = makeStore()
        let group = try await source.addGroup(name: "古风")
        try await source.addImage(groupId: group.id, data: png, suggestedName: "a.png")
        try await source.addImage(groupId: group.id, data: png + Data([7]), suggestedName: "b.png")
        try await source.setDefault(id: group.id, isDefault: true)
        let backup = try await source.exportBackup()

        // Round-trips through JSON (how it's actually stored/uploaded).
        let decoded = try JSONDecoder().decode(CoverGalleryGroupStore.Backup.self, from: JSONEncoder().encode(backup))
        XCTAssertEqual(decoded, backup)

        let target = makeStore()
        let other = try await target.addGroup(name: "本机的")
        try await target.setDefault(id: other.id, isDefault: true)
        // A local file already named a.png must not be overwritten by the restored group's a.png.
        try await target.addImage(groupId: other.id, data: Data([1, 1, 1]), suggestedName: "a.png")

        let counts = try await target.restore(decoded)
        XCTAssertEqual(counts.inserted, 1)
        XCTAssertEqual(counts.updated, 0)
        let groups = try await target.groups()
        XCTAssertEqual(groups.map(\.name), ["本机的", "古风"])
        XCTAssertEqual(groups.map(\.isDefault), [false, true])
        let restored = groups[1]
        XCTAssertEqual(restored.images.count, 2)
        XCTAssertNotEqual(restored.images[0].fileName, "a.png")
        let bytes = try Data(contentsOf: await target.fileURL(for: restored.images[1]))
        XCTAssertEqual(bytes, png + Data([7]))
        let untouched = try Data(contentsOf: await target.fileURL(for: groups[0].images[0]))
        XCTAssertEqual(untouched, Data([1, 1, 1]))
    }

    func testRestoringAgainUpdatesInPlaceAndDropsRemovedImages() async throws {
        let store = makeStore()
        let group = try await store.addGroup(name: "g")
        try await store.addImage(groupId: group.id, data: png, suggestedName: "keep.png")
        let backup = try await store.exportBackup()
        let extra = try await store.addImage(groupId: group.id, data: png, suggestedName: "extra.png")
        let extraPath = await store.fileURL(for: try XCTUnwrap(extra)).path

        let counts = try await store.restore(backup)
        XCTAssertEqual(counts.updated, 1)
        let images = try await store.groups()[0].images
        XCTAssertEqual(images.map(\.fileName), ["keep.png"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: extraPath))
    }
}
