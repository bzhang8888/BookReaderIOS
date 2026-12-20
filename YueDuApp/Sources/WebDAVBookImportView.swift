import SwiftUI
import Persistence
import NetworkClient
import WebBookOrchestrator

/// Browses a WebDAV folder to pick a .txt / .epub / .pdf file to import as a local book -- distinct from WebDAV
/// *backup* (`BackupSettingsView`), which syncs the app's own data; this pulls in book files the
/// user already has stored on their WebDAV server. Shares the same stored server URL/username
/// (`@AppStorage("webdav.baseURL")`/`"webdav.username"`) and Keychain-stored password as backup,
/// since it's realistically the same account either way. Recurses into itself (with a deeper
/// `path`) for subfolders rather than needing a separate navigation stack of distinct view types.
struct WebDAVBookImportView: View {
    var path: String = ""

    @EnvironmentObject private var env: AppEnvironment
    @AppStorage("webdav.baseURL") private var baseURL: String = ""
    @AppStorage("webdav.username") private var username: String = ""
    @State private var items: [WebDAVItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isImporting = false
    /// Result of the last import (success or failure) -- an alert, so a failed import no longer
    /// replaces the folder listing with a full-screen "加载失败" the way reusing `errorMessage` did.
    @State private var importResult: String?

    var body: some View {
        List {
            if baseURL.isEmpty {
                ContentUnavailableView(
                    "还没有配置 WebDAV", systemImage: "externaldrive.badge.exclamationmark",
                    description: Text("先在\u{201C}备份与同步\u{201D}里填好服务器地址")
                )
            } else if let errorMessage {
                ContentUnavailableView("加载失败", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else if items.isEmpty && !isLoading {
                ContentUnavailableView("文件夹是空的", systemImage: "folder")
            }
            ForEach(items) { item in
                itemRow(item)
            }
        }
        .overlay {
            if isLoading || isImporting {
                ProgressView()
            }
        }
        .navigationTitle(currentFolderName)
        .navigationBarTitleDisplayMode(.inline)
        .alert("导入", isPresented: Binding(get: { importResult != nil }, set: { if !$0 { importResult = nil } })) {
            Button("好") { importResult = nil }
        } message: {
            Text(importResult ?? "")
        }
        .task { await reload() }
    }

    private var currentFolderName: String {
        path.isEmpty ? "WebDAV 书籍" : (path.split(separator: "/").last.map(String.init) ?? "WebDAV 书籍")
    }

    @ViewBuilder
    private func itemRow(_ item: WebDAVItem) -> some View {
        if item.isDirectory {
            NavigationLink {
                WebDAVBookImportView(path: childPath(item))
            } label: {
                Label(item.name, systemImage: "folder")
            }
        } else {
            Button {
                Task { await importFile(item) }
            } label: {
                Label(item.name, systemImage: LocalImportParser.isSupported(fileName: item.name) ? "doc.text" : "doc")
            }
            .disabled(isImporting || !LocalImportParser.isSupported(fileName: item.name))
        }
    }

    private func childPath(_ item: WebDAVItem) -> String {
        let trimmedBase = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmedBase.isEmpty ? item.name : "\(trimmedBase)/\(item.name)"
    }

    private func makeClient() -> WebDAVClient {
        let password = KeychainStore.get("webdav.password") ?? ""
        return WebDAVClient(
            httpClient: env.httpClient, config: WebDAVConfig(baseURL: baseURL, username: username, password: password)
        )
    }

    private func reload() async {
        guard !baseURL.isEmpty else { return }
        isLoading = true
        errorMessage = nil
        do {
            let fetched = try await makeClient().listDirectory(path: path)
            items = fetched.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        } catch {
            errorMessage = FriendlyError.message(for: error)
        }
        isLoading = false
    }

    /// Downloads the raw bytes (`WebDAVClient.downloadData`) and runs them through the same
    /// TXT / EPUB / PDF parser as the Files-picker import -- so a GBK .txt now decodes correctly
    /// (charset auto-detection needs the original bytes, which the old string-based download had
    /// already mangled), and .epub/.pdf work too. Same dedup-by-title and long-chapter-split
    /// setting as local import.
    private func importFile(_ item: WebDAVItem) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let data = try await makeClient().downloadData(path: childPath(item))
            let fileTitle = (item.name as NSString).deletingPathExtension
            let patterns = ((try? await env.txtSplitRuleStore.enabled()) ?? []).map(\.pattern)
            let parsed = try await LocalImportParser.parse(
                data: data, fileExtension: (item.name as NSString).pathExtension, fileTitle: fileTitle,
                splitRules: patterns, charset: nil
            )
            guard !parsed.chapters.isEmpty else {
                importResult = LocalImportError.emptyFile.localizedDescription
                return
            }
            let splitLong = UserDefaults.standard.bool(forKey: LocalImportSettings.splitLongChaptersKey)
            let chapters = (splitLong ? LongChapterSplitter.split(parsed.chapters) : parsed.chapters)
                .map { LocalChapter(title: $0.title, text: $0.text) }
            let existing = ((try? await env.localBookStore.all()) ?? []).first { $0.title == parsed.title }
            if let existing {
                try await env.localBookStore.replaceContent(id: existing.id, title: parsed.title, chapters: chapters)
            } else {
                try await env.localBookStore.add(LocalBook(title: parsed.title, chapters: chapters))
                await env.syncLocalShelf()
            }
            importResult = "已导入「\(parsed.title)」，共 \(chapters.count) 章"
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? FriendlyError.message(for: error)
            importResult = "导入失败: " + reason
        }
    }
}
