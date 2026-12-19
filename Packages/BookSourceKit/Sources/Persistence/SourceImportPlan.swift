import Foundation
import BookSourceModel

/// The preview-and-pick step before a batch book-source import -- Legado's
/// `ImportBookSourceDialog`: every incoming source is labeled 新增 / 更新 / 已有 against what's
/// installed, new and newer ones start checked, and a few "keep my local value" options apply to
/// sources that replace an installed one.
public struct SourceImportPlan {
    public enum Status: Equatable, Sendable {
        /// Not installed yet.
        case new
        /// Installed, and the incoming copy is newer (`lastUpdateTime`).
        case update
        /// Installed, and the incoming copy is not newer -- importing it would just overwrite.
        case existing
    }

    public struct Item: Identifiable, Sendable {
        public let incoming: BookSource
        public let installed: BookSource?
        public let status: Status
        public var id: String { incoming.bookSourceUrl }
    }

    public struct Options: Equatable, Sendable {
        public var keepName: Bool
        public var keepGroup: Bool
        public var keepEnabled: Bool
        /// Added to every imported source's comma-separated group list (Legado's 自定义分组).
        public var extraGroup: String

        public init(keepName: Bool = false, keepGroup: Bool = false, keepEnabled: Bool = false, extraGroup: String = "") {
            self.keepName = keepName
            self.keepGroup = keepGroup
            self.keepEnabled = keepEnabled
            self.extraGroup = extraGroup
        }
    }

    public let items: [Item]

    /// A file listing the same `bookSourceUrl` twice keeps the last copy, matching how
    /// `BookSourceStore.importSources` would have resolved it anyway.
    public init(incoming: [BookSource], installed: [BookSource]) {
        let installedByUrl = Dictionary(installed.map { ($0.bookSourceUrl, $0) }, uniquingKeysWith: { _, last in last })
        var lastIndex: [String: Int] = [:]
        for (index, source) in incoming.enumerated() { lastIndex[source.bookSourceUrl] = index }
        items = incoming.enumerated().compactMap { index, source in
            guard lastIndex[source.bookSourceUrl] == index else { return nil }
            let local = installedByUrl[source.bookSourceUrl]
            let status: Status
            if let local {
                status = (source.lastUpdateTime ?? 0) > (local.lastUpdateTime ?? 0) ? .update : .existing
            } else {
                status = .new
            }
            return Item(incoming: source, installed: local, status: status)
        }
    }

    /// Legado's default selection: everything new or newer.
    public var defaultSelection: Set<String> {
        Set(items.filter { $0.status != .existing }.map(\.id))
    }

    public func count(_ status: Status) -> Int { items.filter { $0.status == status }.count }

    /// The sources to hand to `BookSourceStore.importSources`, in file order, options applied.
    public func sourcesToImport(selected: Set<String>, options: Options) -> [BookSource] {
        let extra = options.extraGroup.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { selected.contains($0.id) }.map { item in
            var source = item.incoming
            if let local = item.installed {
                if options.keepName { source.bookSourceName = local.bookSourceName }
                if options.keepGroup { source.bookSourceGroup = local.bookSourceGroup }
                if options.keepEnabled {
                    source.enabled = local.enabled
                    source.enabledExplore = local.enabledExplore
                }
            }
            if !extra.isEmpty {
                var groups = (source.bookSourceGroup ?? "")
                    .split(whereSeparator: { ",，;；".contains($0) })
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !groups.contains(extra) { groups.append(extra) }
                source.bookSourceGroup = groups.joined(separator: ",")
            }
            return source
        }
    }
}
