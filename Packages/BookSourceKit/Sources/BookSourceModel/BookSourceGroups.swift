import Foundation

/// Legado's `bookSourceGroup` can hold several groups ("精品,快速"); these edit one group in such
/// a string without disturbing the others (书源管理 batch 加入分组 / 移除分组).
public enum BookSourceGroups {
    /// The groups in `raw`, in order, trimmed, without duplicates (split on , ; ，；).
    public static func names(_ raw: String?) -> [String] {
        var seen = Set<String>()
        return (raw ?? "")
            .split(whereSeparator: { ",;，；".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public static func adding(_ group: String, to raw: String?) -> String {
        let name = group.trimmingCharacters(in: .whitespacesAndNewlines)
        var current = names(raw)
        if !name.isEmpty, !current.contains(name) { current.append(name) }
        return current.joined(separator: ",")
    }

    /// `nil` once no group is left.
    public static func removing(_ group: String, from raw: String?) -> String? {
        let remaining = names(raw).filter { $0 != group.trimmingCharacters(in: .whitespacesAndNewlines) }
        return remaining.isEmpty ? nil : remaining.joined(separator: ",")
    }

    /// 置顶 / 置底: the given sources moved to the start or end of the list, everything keeping
    /// its relative order.
    public static func moving(_ urls: Set<String>, toTop: Bool, in sources: [BookSource]) -> [BookSource] {
        let picked = sources.filter { urls.contains($0.bookSourceUrl) }
        let rest = sources.filter { !urls.contains($0.bookSourceUrl) }
        return toTop ? picked + rest : rest + picked
    }
}
