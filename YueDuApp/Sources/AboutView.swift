import SwiftUI
import BookSourceModel

struct AboutView: View {
    @EnvironmentObject private var env: AppEnvironment
    @AppStorage(AppUpdateService.autoCheckKey) private var autoCheckUpdates = true
    @State private var isCheckingUpdate = false
    @State private var availableUpdate: AppUpdateInfo?
    @State private var updateStatus: String?

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }
    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "book.pages")
                        .font(.system(size: 48))
                        .foregroundStyle(.blue)
                    Text("拾光")
                        .font(.title2.bold())
                    Text("版本 \(version) (\(build))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .listRowBackground(Color.clear)

            Section {
                Button {
                    Task { await checkForUpdate() }
                } label: {
                    HStack {
                        Text("检查更新")
                        Spacer()
                        if isCheckingUpdate {
                            ProgressView()
                        } else if let updateStatus {
                            Text(updateStatus).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(isCheckingUpdate)
                Toggle("启动时自动检查更新", isOn: $autoCheckUpdates)
            } header: {
                Text("更新")
            } footer: {
                Text("从拾光的更新源检查新版本，有新版时可以一键交给 LiveContainer 安装。")
            }

            Section("关于") {
                Text("一个从零开始写的书源阅读器，兼容 Legado 的书源规则格式。整个项目从 Windows 上开发、通过云端 macOS 编译，是一个学习 iOS 开发的个人项目。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .appUpdateAlert($availableUpdate)
    }

    /// Manual check: always hits the network and ignores "忽略此版本", so a skipped version can
    /// still be installed from here.
    private func checkForUpdate() async {
        isCheckingUpdate = true
        updateStatus = nil
        do {
            if let update = try await AppUpdateService.check(httpClient: env.httpClient) {
                availableUpdate = update
                updateStatus = "有新版本 \(update.version)"
            } else {
                updateStatus = "已是最新版本"
            }
        } catch {
            updateStatus = "检查失败"
        }
        isCheckingUpdate = false
    }
}
