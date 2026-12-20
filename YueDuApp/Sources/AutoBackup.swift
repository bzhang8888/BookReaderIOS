import SwiftUI
import UIKit
import NetworkClient
import WebBookOrchestrator
import Persistence

/// 自动备份 + 历史备份 (Legado: 每天自动备份一次, 保留多份, 从中选一份恢复). Each backup is one
/// dated whole-backup file -- the same JSON as 导出到文件 -- kept on this phone and, when WebDAV is set
/// up, in its history folder too. The file name carries the 设备名称, so devices sharing a folder only
/// ever prune their own.
@MainActor
enum AutoBackup {
    nonisolated static let enabledKey = "backup.auto.enabled"
    nonisolated static let intervalKey = "backup.auto.intervalDays"
    nonisolated static let keepKey = "backup.auto.keep"
    nonisolated static let deviceNameKey = "backup.deviceName"
    nonisolated static let folderKey = "backup.historyFolder"
    /// Seconds since 1970 of the last backup made here.
    nonisolated static let lastKey = "backup.auto.last"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var intervalDays: Int { max(UserDefaults.standard.object(forKey: intervalKey) as? Int ?? 1, 1) }
    static var keep: Int { min(max(UserDefaults.standard.object(forKey: keepKey) as? Int ?? 7, 1), 30) }
    static var defaultDeviceName: String { UIDevice.current.name }
    static var deviceName: String { UserDefaults.standard.string(forKey: deviceNameKey) ?? defaultDeviceName }

    static var folder: String {
        let raw = (UserDefaults.standard.string(forKey: folderKey) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return raw.isEmpty ? "backups" : raw
    }

    static var lastBackup: Date? {
        let seconds = UserDefaults.standard.double(forKey: lastKey)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    static var localDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Backups", isDirectory: true)
    }

    private static var isRunning = false

    /// App launch / going to the background: one backup when it's on and one is due.
    static func runIfDue(env: AppEnvironment) async {
        guard isEnabled, !isRunning, BackupHistory.isDue(last: lastBackup, now: Date(), intervalDays: intervalDays) else { return }
        _ = try? await backUpNow(env: env)
    }

    /// Makes one history backup now and says where it went.
    @discardableResult
    static func backUpNow(env: AppEnvironment) async throws -> String {
        guard !isRunning else { return "正在备份" }
        isRunning = true
        defer { isRunning = false }

        let data = try await LocalBackupBundle.make(env: env, categories: BackupCategory.stored()).encoded()
        let name = BackupHistory.fileName(date: Date(), device: deviceName)
        try FileManager.default.createDirectory(at: localDirectory, withIntermediateDirectories: true)
        try data.write(to: localDirectory.appendingPathComponent(name), options: .atomic)
        for file in BackupHistory.filesToDelete(localFiles(), keep: keep, device: deviceName) {
            try? FileManager.default.removeItem(at: localDirectory.appendingPathComponent(file.name))
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastKey)

        guard let client = WebDAVSettings.client(httpClient: env.httpClient) else { return "本机" }
        do {
            try await upload(data, name: name, client: client)
            if let remote = try? await remoteFiles(client: client) {
                for file in BackupHistory.filesToDelete(remote, keep: keep, device: deviceName) {
                    try? await client.delete(path: "\(folder)/\(file.name)")
                }
            }
            return "本机和 WebDAV"
        } catch {
            return "本机（WebDAV 上传失败：\(FriendlyError.message(for: error))）"
        }
    }

    static func localFiles() -> [BackupHistoryFile] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: localDirectory.path)) ?? []
        return BackupHistory.files(named: names)
    }

    /// The WebDAV history folder's backups; no folder yet means none.
    static func remoteFiles(client: WebDAVClient) async throws -> [BackupHistoryFile] {
        do {
            return BackupHistory.files(named: try await client.listDirectory(path: folder + "/").filter { !$0.isDirectory }.map(\.name))
        } catch WebDAVClientError.unexpectedStatus(404) {
            return []
        }
    }

    static func data(of file: BackupHistoryFile, remote: Bool, env: AppEnvironment) async throws -> Data {
        if remote {
            guard let client = WebDAVSettings.client(httpClient: env.httpClient) else { throw CocoaError(.fileNoSuchFile) }
            return try await client.downloadData(path: "\(folder)/\(file.name)")
        }
        return try Data(contentsOf: localDirectory.appendingPathComponent(file.name))
    }

    static func delete(_ file: BackupHistoryFile, remote: Bool, env: AppEnvironment) async throws {
        if remote {
            guard let client = WebDAVSettings.client(httpClient: env.httpClient) else { return }
            try await client.delete(path: "\(folder)/\(file.name)")
        } else {
            try FileManager.default.removeItem(at: localDirectory.appendingPathComponent(file.name))
        }
    }

    /// Uploads into the history folder, creating it the first time.
    private static func upload(_ data: Data, name: String, client: WebDAVClient) async throws {
        let content = String(data: data, encoding: .utf8) ?? ""
        let path = "\(folder)/\(name)"
        do {
            try await client.upload(path: path, content: content)
        } catch WebDAVClientError.unexpectedStatus(let status) where status == 404 || status == 409 {
            try await client.makeDirectoryIfNeeded(path: folder + "/")
            try await client.upload(path: path, content: content)
        }
    }
}

/// 历史备份: every backup on this phone and in the WebDAV history folder, newest first -- pick one to
/// restore it (with the usual preview before anything is written), swipe to delete.
struct BackupHistoryView: View {
    let onRestore: (Data) -> Void

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var local: [BackupHistoryFile] = []
    @State private var remote: [BackupHistoryFile] = []
    @State private var remoteNote: String?
    @State private var hasWebDAV = false
    @State private var openingName: String?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                if local.isEmpty {
                    Text("本机还没有历史备份").foregroundStyle(.secondary)
                }
                ForEach(local) { file in row(file, remote: false) }
            } header: {
                Text("本机")
            }
            if hasWebDAV {
                Section {
                    if remote.isEmpty && remoteNote == nil {
                        Text("WebDAV 上还没有历史备份").foregroundStyle(.secondary)
                    }
                    ForEach(remote) { file in row(file, remote: true) }
                } header: {
                    Text("WebDAV · \(AutoBackup.folder)")
                } footer: {
                    if let remoteNote { Text(remoteNote) }
                }
            }
            if let errorMessage {
                Section {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("历史备份")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ file: BackupHistoryFile, remote: Bool) -> some View {
        Button {
            Task { await open(file, remote: remote) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.date.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(.primary)
                    Text(file.device.isEmpty ? "未命名设备" : file.device)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if openingName == file.name {
                    ProgressView()
                } else {
                    Text("恢复").font(.subheadline).foregroundStyle(Color.accentColor)
                }
            }
        }
        .disabled(openingName != nil)
        .swipeActions {
            Button(role: .destructive) {
                Task { await delete(file, remote: remote) }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func load() async {
        local = AutoBackup.localFiles()
        guard let client = WebDAVSettings.client(httpClient: env.httpClient) else {
            hasWebDAV = false
            return
        }
        hasWebDAV = true
        do {
            remote = try await AutoBackup.remoteFiles(client: client)
            remoteNote = nil
        } catch {
            remote = []
            remoteNote = "读取失败：" + FriendlyError.message(for: error)
        }
    }

    private func open(_ file: BackupHistoryFile, remote: Bool) async {
        openingName = file.name
        errorMessage = nil
        defer { openingName = nil }
        do {
            let data = try await AutoBackup.data(of: file, remote: remote, env: env)
            onRestore(data)
            dismiss()
        } catch {
            errorMessage = "打开备份失败：" + FriendlyError.message(for: error)
        }
    }

    private func delete(_ file: BackupHistoryFile, remote: Bool) async {
        do {
            try await AutoBackup.delete(file, remote: remote, env: env)
            await load()
        } catch {
            errorMessage = "删除失败：" + FriendlyError.message(for: error)
        }
    }
}
