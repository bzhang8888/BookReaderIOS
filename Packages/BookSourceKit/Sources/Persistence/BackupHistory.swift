import Foundation

/// One dated whole-backup file (自动备份 / 历史备份), e.g. `backup-2026-12-20-213005-iPhone.json`.
public struct BackupHistoryFile: Equatable, Sendable, Identifiable {
    public let name: String
    public let date: Date
    /// The 设备名称 it was made on ("" when none was set).
    public let device: String
    public var id: String { name }
}

/// Naming, reading back, timing and pruning of history backups. Like Legado's `backup{date}-{设备名}.zip`,
/// the device name is in the file name, so several devices can share one WebDAV folder and each
/// only ever prunes its own.
public enum BackupHistory {
    public static let prefix = "backup-"
    public static let fileExtension = ".json"
    private static let stampFormat = "yyyy-MM-dd-HHmmss"

    public static func fileName(date: Date, device: String, timeZone: TimeZone = .current) -> String {
        let device = sanitizedDevice(device)
        return prefix + stamp(date, timeZone: timeZone) + (device.isEmpty ? "" : "-" + device) + fileExtension
    }

    /// A history backup's details from its file name; nil for any other file.
    public static func parse(_ name: String, timeZone: TimeZone = .current) -> BackupHistoryFile? {
        guard name.hasPrefix(prefix), name.hasSuffix(fileExtension) else { return nil }
        let body = name.dropFirst(prefix.count).dropLast(fileExtension.count)
        let stampLength = stampFormat.count
        guard body.count >= stampLength else { return nil }
        let stampText = String(body.prefix(stampLength))
        let rest = body.dropFirst(stampLength)
        guard rest.isEmpty || rest.hasPrefix("-"), let date = formatter(timeZone).date(from: stampText) else { return nil }
        return BackupHistoryFile(name: name, date: date, device: String(rest.dropFirst()))
    }

    /// Newest first.
    public static func files(named names: [String], timeZone: TimeZone = .current) -> [BackupHistoryFile] {
        names.compactMap { parse($0, timeZone: timeZone) }.sorted { ($0.date, $0.name) > ($1.date, $1.name) }
    }

    /// A device name that's safe in a file name: no path or reserved characters, at most 30 long.
    public static func sanitizedDevice(_ device: String) -> String {
        let illegal = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.newlines)
        let cleaned = device.unicodeScalars.map { illegal.contains($0) ? "_" : String($0) }.joined()
        return String(cleaned.trimmingCharacters(in: .whitespaces).prefix(30))
    }

    /// Whether an automatic backup is due: never made, or `intervalDays` since the last one (an
    /// hour's slack, so a daily backup made at 9:05 is still due at 9:00 the next day).
    public static func isDue(last: Date?, now: Date, intervalDays: Int) -> Bool {
        guard let last else { return true }
        let interval = Double(max(intervalDays, 1)) * 86_400 - 3_600
        return now.timeIntervalSince(last) >= interval || now < last
    }

    /// This device's backups beyond the newest `keep` -- other devices' files are left alone.
    public static func filesToDelete(_ files: [BackupHistoryFile], keep: Int, device: String) -> [BackupHistoryFile] {
        let mine = files.filter { $0.device == sanitizedDevice(device) }.sorted { ($0.date, $0.name) > ($1.date, $1.name) }
        return Array(mine.dropFirst(max(keep, 1)))
    }

    private static func stamp(_ date: Date, timeZone: TimeZone) -> String {
        formatter(timeZone).string(from: date)
    }

    private static func formatter(_ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = stampFormat
        return formatter
    }
}
