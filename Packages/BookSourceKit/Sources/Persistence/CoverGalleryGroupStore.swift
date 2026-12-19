import Foundation
import WebBookOrchestrator

/// One image in a cover gallery group; the file lives in `CoverGalleryGroupStore`'s image directory.
public struct CoverGalleryImage: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var fileName: String
    public var order: Int
}

/// Legado's 封面图集 group (`CoverGalleryGroup` + its images). At most one group is the default:
/// books with no cover of their own show an image picked from it.
public struct CoverGalleryGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var isDefault: Bool
    public var createdAt: Date
    /// Changes which image each book gets from this group (Legado's "重新随机").
    public var randomSeed: Int64
    public var images: [CoverGalleryImage]
}

/// Stable "which default cover does this book get" -- Legado's `CoverGalleryRepository.stableIndex`
/// (31-multiplier string hash over "groupId:seed:identity"), so a book keeps the same placeholder
/// cover across launches until the user re-randomizes.
public enum CoverGalleryPicker {
    public static func stableIndex(key: String, size: Int) -> Int {
        guard size > 1 else { return 0 }
        var hash: Int64 = 1_125_899_906_842_597
        for unit in key.utf16 {
            hash = hash &* 31 &+ Int64(unit)
        }
        return Int((hash % Int64(size)).magnitude)
    }

    /// The default-cover pool as plain values, so a list can pick per row without an actor hop.
    public struct Pool: Equatable, Sendable {
        public var groupId: String
        public var seed: Int64
        public var fileURLs: [URL]

        public init(groupId: String, seed: Int64, fileURLs: [URL]) {
            self.groupId = groupId
            self.seed = seed
            self.fileURLs = fileURLs
        }

        public func cover(for identity: String) -> URL? {
            guard !fileURLs.isEmpty else { return nil }
            let key = "\(groupId):\(seed):\(identity.isEmpty ? "default" : identity)"
            return fileURLs[CoverGalleryPicker.stableIndex(key: key, size: fileURLs.count)]
        }
    }
}

public actor CoverGalleryGroupStore {
    public enum GalleryError: LocalizedError, Equatable {
        case noImagesInZip
        case emptyGroup

        public var errorDescription: String? {
            switch self {
            case .noImagesInZip: return "压缩包里没有可导入的图片"
            case .emptyGroup: return "空图集不能导出"
            }
        }
    }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "heif"]

    private let store: JSONFileStore<[CoverGalleryGroup]>
    /// `nonisolated`: an immutable `URL`, readable from the app module without an actor hop.
    public nonisolated let imageDirectory: URL

    public init(fileURL: URL, imageDirectory: URL) {
        store = JSONFileStore(fileURL: fileURL)
        self.imageDirectory = imageDirectory
    }

    public func groups() async throws -> [CoverGalleryGroup] {
        try await store.load() ?? []
    }

    public func fileURL(for image: CoverGalleryImage) -> URL {
        imageDirectory.appendingPathComponent(image.fileName)
    }

    @discardableResult
    public func addGroup(name: String) async throws -> CoverGalleryGroup {
        var all = try await groups()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = CoverGalleryGroup(
            id: UUID().uuidString, name: trimmed.isEmpty ? "封面图集" : trimmed, isDefault: false,
            createdAt: Date(), randomSeed: 0, images: []
        )
        all.append(group)
        try await store.save(all)
        return group
    }

    public func renameGroup(id: String, to name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try await mutate(id) { $0.name = trimmed }
    }

    /// Deletes the group and its image files.
    public func deleteGroup(id: String) async throws {
        var all = try await groups()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        for image in all[index].images {
            try? FileManager.default.removeItem(at: fileURL(for: image))
        }
        all.remove(at: index)
        try await store.save(all)
    }

    /// Only one default group at a time; `isDefault: false` just clears it.
    public func setDefault(id: String, isDefault: Bool) async throws {
        var all = try await groups()
        for index in all.indices {
            if all[index].id == id {
                all[index].isDefault = isDefault
            } else if isDefault {
                all[index].isDefault = false
            }
        }
        try await store.save(all)
    }

    public func rerandomize(id: String) async throws {
        try await mutate(id) { $0.randomSeed = Int64(Date().timeIntervalSince1970 * 1000) }
    }

    /// Copies image bytes into the gallery directory under a unique file name.
    @discardableResult
    public func addImage(groupId: String, data: Data, suggestedName: String) async throws -> CoverGalleryImage? {
        var all = try await groups()
        guard let index = all.firstIndex(where: { $0.id == groupId }) else { return nil }
        let fileName = try writeImage(data, suggestedName: suggestedName)
        let image = CoverGalleryImage(
            id: UUID().uuidString, fileName: fileName, order: (all[index].images.map(\.order).max() ?? -1) + 1
        )
        all[index].images.append(image)
        try await store.save(all)
        return image
    }

    public func deleteImage(groupId: String, imageId: String) async throws {
        var all = try await groups()
        guard let index = all.firstIndex(where: { $0.id == groupId }),
              let imageIndex = all[index].images.firstIndex(where: { $0.id == imageId }) else { return }
        try? FileManager.default.removeItem(at: fileURL(for: all[index].images[imageIndex]))
        all[index].images.remove(at: imageIndex)
        try await store.save(all)
    }

    /// Legado's `importZip`: a new group named after the archive, holding every image entry (any
    /// folder structure inside the zip is flattened; non-image entries are skipped).
    @discardableResult
    public func importZip(_ data: Data, archiveName: String) async throws -> CoverGalleryGroup {
        let zip = try ZipReader(data: data)
        let imageEntries = zip.entries.filter { entry in
            let name = Self.baseName(entry.name)
            return !entry.name.hasSuffix("/") && !name.hasPrefix(".") && Self.isImageFileName(name)
        }
        guard !imageEntries.isEmpty else { throw GalleryError.noImagesInZip }

        var images: [CoverGalleryImage] = []
        for (order, entry) in imageEntries.enumerated() {
            guard let bytes = try? zip.extract(entry) else { continue }
            let fileName = try writeImage(bytes, suggestedName: Self.baseName(entry.name))
            images.append(CoverGalleryImage(id: UUID().uuidString, fileName: fileName, order: order))
        }
        guard !images.isEmpty else { throw GalleryError.noImagesInZip }

        let baseName = (archiveName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = try await groups()
        let group = CoverGalleryGroup(
            id: UUID().uuidString, name: baseName.isEmpty ? "封面图集" : baseName, isDefault: false,
            createdAt: Date(), randomSeed: 0, images: images
        )
        all.append(group)
        try await store.save(all)
        return group
    }

    /// Legado's `exportGroupZip`: the group's images (in order, de-duplicated names) as a zip.
    public func exportZip(groupId: String) async throws -> Data {
        guard let group = try await groups().first(where: { $0.id == groupId }) else { throw GalleryError.emptyGroup }
        var writer = ZipWriter()
        var usedNames = Set<String>()
        var count = 0
        for image in group.images.sorted(by: { $0.order < $1.order }) {
            guard let bytes = try? Data(contentsOf: fileURL(for: image)) else { continue }
            writer.addEntry(name: Self.uniqueName(image.fileName, avoiding: &usedNames), data: bytes)
            count += 1
        }
        guard count > 0 else { throw GalleryError.emptyGroup }
        return writer.finalize()
    }

    /// Current default-cover pool, or nil when no default group (or it has no images).
    public func defaultPool() async -> CoverGalleryPicker.Pool? {
        guard let group = (try? await groups())?.first(where: \.isDefault) else { return nil }
        let urls = group.images.sorted(by: { $0.order < $1.order }).map(fileURL(for:))
        guard !urls.isEmpty else { return nil }
        return CoverGalleryPicker.Pool(groupId: group.id, seed: group.randomSeed, fileURLs: urls)
    }

    // MARK: - Backup

    /// Everything needed to rebuild the gallery elsewhere: groups plus the image bytes, keyed by
    /// file name (unique within the image directory). `Data` encodes as base64 in JSON, so this
    /// rides along in the same JSON-based WebDAV / local-file backup as every other category.
    public struct Backup: Codable, Equatable, Sendable {
        public var groups: [CoverGalleryGroup]
        public var imageData: [String: Data]
    }

    public func exportBackup() async throws -> Backup {
        let all = try await groups()
        var data: [String: Data] = [:]
        for image in all.flatMap(\.images) {
            if let bytes = try? Data(contentsOf: fileURL(for: image)) { data[image.fileName] = bytes }
        }
        return Backup(groups: all, imageData: data)
    }

    /// Upserts by group id. An image already present locally (same image id in the same group)
    /// overwrites its existing file; new images get a fresh non-colliding file name; images the
    /// backup dropped from a group are deleted. Images whose bytes are missing from the backup are
    /// skipped. If a restored group is the default, it stays the only default.
    @discardableResult
    public func restore(_ backup: Backup) async throws -> (inserted: Int, updated: Int) {
        var all = try await groups()
        var inserted = 0
        var updated = 0
        for incoming in backup.groups {
            var group = incoming
            let existingIndex = all.firstIndex { $0.id == group.id }
            let localById = existingIndex.map { index in
                Dictionary(all[index].images.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            } ?? [:]
            group.images = try group.images.compactMap { image in
                guard let bytes = backup.imageData[image.fileName] else { return nil }
                var restored = image
                if let local = localById[image.id] {
                    restored.fileName = local.fileName
                    try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
                    try bytes.write(to: fileURL(for: local), options: .atomic)
                } else {
                    restored.fileName = try writeImage(bytes, suggestedName: image.fileName)
                }
                return restored
            }
            if let existingIndex {
                let keptIds = Set(group.images.map(\.id))
                for old in all[existingIndex].images where !keptIds.contains(old.id) {
                    try? FileManager.default.removeItem(at: fileURL(for: old))
                }
                all[existingIndex] = group
                updated += 1
            } else {
                all.append(group)
                inserted += 1
            }
        }
        if let defaultId = backup.groups.last(where: \.isDefault)?.id {
            for index in all.indices { all[index].isDefault = all[index].id == defaultId }
        }
        try await store.save(all)
        return (inserted, updated)
    }

    // MARK: - Helpers

    private func mutate(_ id: String, _ change: (inout CoverGalleryGroup) -> Void) async throws {
        var all = try await groups()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[index])
        try await store.save(all)
    }

    private func writeImage(_ data: Data, suggestedName: String) throws -> String {
        try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: imageDirectory.path)) ?? [])
        var used = existing
        let cleaned = Self.sanitizedFileName(suggestedName)
        let fileName = Self.uniqueName(cleaned, avoiding: &used)
        try data.write(to: imageDirectory.appendingPathComponent(fileName), options: .atomic)
        return fileName
    }

    static func baseName(_ path: String) -> String {
        String(path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? Substring(path))
    }

    static func isImageFileName(_ name: String) -> Bool {
        imageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func sanitizedFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "cover.jpg" : cleaned
    }

    /// "a.jpg" → "a.jpg", then "a(1).jpg", "a(2).jpg"… -- Legado's `uniqueFileName`.
    static func uniqueName(_ name: String, avoiding used: inout Set<String>) -> String {
        let ns = name as NSString
        let stem = ns.deletingPathExtension
        let ext = ns.pathExtension
        var candidate = name
        var counter = 1
        while used.contains(candidate) {
            candidate = ext.isEmpty ? "\(stem)(\(counter))" : "\(stem)(\(counter)).\(ext)"
            counter += 1
        }
        used.insert(candidate)
        return candidate
    }
}
