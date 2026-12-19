import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import Persistence

/// A local image file shown as a thumbnail. Loaded off the main thread once per URL -- `AsyncImage`
/// is built around network loading and doesn't cache, and decoding in `body` would redo it on every
/// render.
struct LocalImageThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .task(id: url) {
            let path = url.path
            image = await Task.detached(priority: .utility) { UIImage(contentsOfFile: path) }.value
        }
    }
}

/// The 封面图集 section of the cover management screen -- Legado's cover gallery groups: create,
/// rename, delete, mark one as the default-cover source, re-randomize, ZIP import/export.
struct CoverGalleryGroupsSection: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var groups: [CoverGalleryGroup] = []
    @State private var isImportingZip = false
    @State private var renameTarget: CoverGalleryGroup?
    @State private var nameDraft = ""
    @State private var isCreating = false
    @State private var exportURL: URL?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("封面图集").font(.headline)
                Spacer()
                Menu {
                    Button {
                        nameDraft = ""
                        isCreating = true
                    } label: {
                        Label("新建图集", systemImage: "plus")
                    }
                    Button {
                        isImportingZip = true
                    } label: {
                        Label("从 ZIP 导入", systemImage: "doc.zipper")
                    }
                } label: {
                    Image(systemName: "plus.circle")
                }
            }
            Text("把一个图集设为默认后，书架上没有封面的书会从里面挑一张图（每本书固定一张，可以重新随机）。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if groups.isEmpty {
                Text("还没有图集").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
            }
            ForEach(groups) { group in
                NavigationLink {
                    CoverGalleryGroupDetailView(groupId: group.id, title: group.name)
                } label: {
                    groupRow(group)
                }
                .buttonStyle(.plain)
                .contextMenu { groupMenu(group) }
            }
        }
        .padding(.horizontal)
        .task { await reload() }
        .fileImporter(isPresented: $isImportingZip, allowedContentTypes: [.zip]) { result in
            Task { await importZip(result) }
        }
        .alert("新建图集", isPresented: $isCreating) {
            TextField("名称", text: $nameDraft)
            Button("创建") { Task { try? await env.coverGalleryGroupStore.addGroup(name: nameDraft); await reload() } }
            Button("取消", role: .cancel) {}
        }
        .alert("重命名", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("名称", text: $nameDraft)
            Button("保存") {
                if let target = renameTarget {
                    Task { try? await env.coverGalleryGroupStore.renameGroup(id: target.id, to: nameDraft); await reload() }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("封面图集", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { if !$0 { exportURL = nil } })) {
            if let exportURL { ShareSheet(items: [exportURL]) }
        }
    }

    private func groupRow(_ group: CoverGalleryGroup) -> some View {
        HStack(spacing: 10) {
            ZStack {
                if let first = group.images.sorted(by: { $0.order < $1.order }).first {
                    LocalImageThumbnail(url: env.coverGalleryGroupStore.imageDirectory.appendingPathComponent(first.fileName))
                } else {
                    Rectangle().fill(.quaternary).overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 40, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(group.name)
                    if group.isDefault {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                    }
                }
                Text("\(group.images.count) 张" + (group.isDefault ? " · 默认封面" : ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func groupMenu(_ group: CoverGalleryGroup) -> some View {
        Button {
            Task { try? await env.coverGalleryGroupStore.setDefault(id: group.id, isDefault: !group.isDefault); await reload() }
        } label: {
            Label(group.isDefault ? "取消默认封面" : "设为默认封面", systemImage: group.isDefault ? "star.slash" : "star")
        }
        if group.isDefault {
            Button {
                Task { try? await env.coverGalleryGroupStore.rerandomize(id: group.id); await reload() }
            } label: {
                Label("重新随机", systemImage: "shuffle")
            }
        }
        Button {
            nameDraft = group.name
            renameTarget = group
        } label: {
            Label("重命名", systemImage: "pencil")
        }
        Button {
            Task { await export(group) }
        } label: {
            Label("导出为 ZIP", systemImage: "square.and.arrow.up")
        }
        Button(role: .destructive) {
            Task { try? await env.coverGalleryGroupStore.deleteGroup(id: group.id); await reload() }
        } label: {
            Label("删除图集", systemImage: "trash")
        }
    }

    private func reload() async {
        groups = (try? await env.coverGalleryGroupStore.groups()) ?? []
    }

    private func importZip(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let group = try await env.coverGalleryGroupStore.importZip(data, archiveName: url.lastPathComponent)
            await reload()
            message = "已导入图集「\(group.name)」，共 \(group.images.count) 张"
        } catch {
            message = error.localizedDescription
        }
    }

    private func export(_ group: CoverGalleryGroup) async {
        do {
            let data = try await env.coverGalleryGroupStore.exportZip(groupId: group.id)
            let name = group.name.replacingOccurrences(of: "/", with: "_")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).zip")
            try data.write(to: url, options: .atomic)
            exportURL = url
        } catch {
            message = error.localizedDescription
        }
    }
}

/// One group's images: add from Photos, long-press to delete.
struct CoverGalleryGroupDetailView: View {
    let groupId: String
    let title: String

    @EnvironmentObject private var env: AppEnvironment
    @State private var images: [CoverGalleryImage] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isAdding = false

    private let columns = [GridItem(.adaptive(minimum: 90), spacing: 12)]

    var body: some View {
        ScrollView {
            if images.isEmpty && !isAdding {
                ContentUnavailableView("图集是空的", systemImage: "photo.on.rectangle", description: Text("点右上角从相册添加图片"))
                    .padding(.top, 60)
            }
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(images) { image in
                    LocalImageThumbnail(url: env.coverGalleryGroupStore.imageDirectory.appendingPathComponent(image.fileName))
                        .frame(width: 90, height: 126)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contextMenu {
                            Button(role: .destructive) {
                                Task {
                                    try? await env.coverGalleryGroupStore.deleteImage(groupId: groupId, imageId: image.id)
                                    await reload()
                                }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }
            .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if isAdding {
                    ProgressView()
                } else {
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: 50, matching: .images) {
                        Label("添加图片", systemImage: "plus")
                    }
                }
            }
        }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await add(items) }
        }
        .task { await reload() }
    }

    private func reload() async {
        let groups = (try? await env.coverGalleryGroupStore.groups()) ?? []
        images = groups.first { $0.id == groupId }?.images.sorted { $0.order < $1.order } ?? []
    }

    private func add(_ items: [PhotosPickerItem]) async {
        isAdding = true
        defer { isAdding = false }
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            try? await env.coverGalleryGroupStore.addImage(groupId: groupId, data: data, suggestedName: "cover.\(ext)")
        }
        pickerItems = []
        await reload()
    }
}
