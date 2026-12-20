import SwiftUI
import NetworkClient
import WebBookOrchestrator

/// 从 WebDAV 选择安卓「阅读」的备份包: Legado uploads `backup{日期}[-设备名].zip` into its WebDAV folder;
/// point 拾光's WebDAV address at that same folder and they're listed here, newest first.
struct LegadoWebDAVBackupList: View {
    let onPick: (Data) -> Void

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var names: [String] = []
    @State private var isLoading = true
    @State private var openingName: String?
    @State private var message: String?

    var body: some View {
        List {
            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            } else if names.isEmpty {
                ContentUnavailableView(
                    "没有找到备份包", systemImage: "archivebox",
                    description: Text(message ?? "把上面的 WebDAV 地址设成安卓「阅读」的 WebDAV 备份文件夹（一般是 …/legado/），这里会列出里面的 backup*.zip。")
                )
            } else {
                Section {
                    ForEach(names, id: \.self) { name in
                        Button {
                            Task { await open(name) }
                        } label: {
                            HStack {
                                Text(name).foregroundStyle(.primary)
                                Spacer()
                                if openingName == name { ProgressView() }
                            }
                        }
                        .disabled(openingName != nil)
                    }
                } footer: {
                    if let message { Text(message).foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("安卓「阅读」备份")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        defer { isLoading = false }
        guard let client = WebDAVSettings.client(httpClient: env.httpClient) else {
            message = "还没有设置 WebDAV 服务器。"
            return
        }
        do {
            names = try await client.listDirectory(path: "")
                .filter { !$0.isDirectory && $0.name.lowercased().hasPrefix("backup") && $0.name.lowercased().hasSuffix(".zip") }
                .map(\.name)
                .sorted(by: >)
            message = nil
        } catch {
            names = []
            message = "读取失败：" + FriendlyError.message(for: error)
        }
    }

    private func open(_ name: String) async {
        guard let client = WebDAVSettings.client(httpClient: env.httpClient) else { return }
        openingName = name
        defer { openingName = nil }
        do {
            let data = try await client.downloadData(path: name)
            onPick(data)
            dismiss()
        } catch {
            message = "下载失败：" + FriendlyError.message(for: error)
        }
    }
}
