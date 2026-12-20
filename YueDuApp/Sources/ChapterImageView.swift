import SwiftUI
import UIKit
import BookSourceModel
import WebBookOrchestrator
import NetworkClient

/// 正文插图 downloads: sent with the book source's own headers plus the chapter page as Referer
/// (sites commonly refuse hotlinked pictures otherwise), decoded off the main thread, kept in
/// memory. Plain `URLSession` rather than the app's `HTTPClient`, which decodes every body as text;
/// both share the same cookie store.
@MainActor
final class ChapterImageLoader {
    static let shared = ChapterImageLoader()
    /// Posted with the address as `object` when a picture arrives, so every view showing that
    /// address (the page and the full-screen viewer) picks it up.
    nonisolated static let didLoad = Notification.Name("ChapterImageLoader.didLoad")

    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var headersBySource: [String: [String: String]] = [:]

    private init() {
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    func cached(_ address: String) -> UIImage? {
        cache.object(forKey: address as NSString)
    }

    func load(_ address: String, source: BookSource?, referer: String?) async -> UIImage? {
        if let image = cached(address) { return image }
        if let running = inFlight[address] { return await running.value }
        let request = ChapterImage.request(for: address, sourceHeaders: headers(for: source), referer: referer)
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            await Self.download(request)
        }
        inFlight[address] = task
        let image = await task.value
        inFlight[address] = nil
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: address as NSString, cost: cost)
            NotificationCenter.default.post(name: Self.didLoad, object: address)
        }
        return image
    }

    /// Worked out once per source -- a header rule can be JS.
    private func headers(for source: BookSource?) -> [String: String] {
        guard let source else { return ["User-Agent": BookSource.defaultUserAgent] }
        let key = source.bookSourceUrl + "\u{1}" + (source.header ?? "")
        if let known = headersBySource[key] { return known }
        let headers = SourceFetcher.headers(for: source)
        headersBySource[key] = headers
        return headers
    }

    nonisolated private static func download(_ request: HTTPRequest) async -> UIImage? {
        guard let url = URL(string: request.url) else { return nil }
        var urlRequest = URLRequest(url: url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        guard let (data, response) = try? await URLSession.shared.data(for: urlRequest) else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        guard let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }
}

/// Where the page's pictures are on screen. The reader handles every tap itself -- a tap gesture
/// on the picture would fight the page-turn drag, which has to win from the first touch -- so it
/// asks this which picture, if any, is under the finger. Not observable on purpose: frames change
/// every frame while scrolling, and nothing needs to redraw for that.
final class ChapterImageHitRegistry {
    private var frames: [String: (address: String, frame: CGRect)] = [:]

    func update(_ key: String, address: String, frame: CGRect?) {
        frames[key] = frame.map { (address: address, frame: $0) }
    }

    func address(at point: CGPoint) -> String? {
        frames.values.first { $0.frame.contains(point) }?.address
    }
}

/// A picture the reader opened full screen.
struct ViewedChapterImage: Identifiable {
    let address: String
    var id: String { address }
}

/// One picture in the 正文, drawn at exactly the height pagination reserved for it
/// (`ChapterImage.displayHeight`), scaled to fit.
struct ChapterImageView: View {
    let address: String
    let height: CGFloat
    var source: BookSource?
    var referer: String?
    /// Reports its on-screen frame so a tap can open it; `nil` where taps can't be matched up
    /// (仿真翻页 hosts pages in UIKit, whose tap points are in another coordinate space).
    var hits: ChapterImageHitRegistry?

    @State private var image: UIImage?
    @State private var failed = false
    @State private var hitKey = UUID().uuidString

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .frame(height: max(height, 1))
            .clipped()
            .task(id: address) { await load() }
            .onReceive(NotificationCenter.default.publisher(for: ChapterImageLoader.didLoad)) { note in
                guard image == nil, note.object as? String == address,
                      let loaded = ChapterImageLoader.shared.cached(address) else { return }
                image = loaded
                failed = false
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                hits?.update(hitKey, address: address, frame: frame)
            }
            .onDisappear { hits?.update(hitKey, address: address, frame: nil) }
    }

    @ViewBuilder
    private var content: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
        } else if failed {
            VStack(spacing: 6) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.title2)
                Text("图片加载失败，点按图片重试")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func load() async {
        if let hit = ChapterImageLoader.shared.cached(address) {
            image = hit
            failed = false
            return
        }
        image = nil
        failed = false
        let loaded = await ChapterImageLoader.shared.load(address, source: source, referer: referer)
        guard !Task.isCancelled else { return }
        image = loaded
        failed = loaded == nil
    }
}

/// Full-screen picture (tap a 正文插图, or 「查看大图」 in its long-press menu): pinch or double-tap
/// to zoom, drag to look around, tap or swipe down to close, share / save from the corner.
struct ChapterImageViewer: View {
    let address: String
    var source: BookSource?
    var referer: String?

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var failed = false
    @State private var scale: CGFloat = 1
    @State private var settledScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(magnify)
                    .simultaneousGesture(pan)
                    .onTapGesture(count: 2) { toggleZoom() }
                    .onTapGesture { dismiss() }
            } else if failed {
                VStack(spacing: 12) {
                    Text("图片加载失败")
                        .foregroundStyle(.white)
                    Button("重试") {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .overlay(alignment: .top) { toolbar }
        .statusBarHidden()
        .task { await load() }
    }

    private var toolbar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .padding(10)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("关闭")
            Spacer()
            if let image {
                let picture = Image(uiImage: image)
                ShareLink(item: picture, preview: SharePreview("插图", image: picture)) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.headline)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("分享或保存")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                scale = min(max(settledScale * value.magnification, 1), 6)
            }
            .onEnded { _ in
                settledScale = scale
                if scale <= 1.01 {
                    withAnimation(.spring()) { reset() }
                }
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { value in
                if scale > 1 {
                    offset = CGSize(
                        width: settledOffset.width + value.translation.width,
                        height: settledOffset.height + value.translation.height
                    )
                } else {
                    offset = CGSize(width: 0, height: value.translation.height)
                }
            }
            .onEnded { value in
                if scale > 1 {
                    settledOffset = offset
                } else if abs(value.translation.height) > 120 {
                    dismiss()
                } else {
                    withAnimation(.spring()) { offset = .zero }
                }
            }
    }

    private func toggleZoom() {
        withAnimation(.spring()) {
            if scale > 1 {
                reset()
            } else {
                scale = 2.5
                settledScale = 2.5
            }
        }
    }

    private func reset() {
        scale = 1
        settledScale = 1
        offset = .zero
        settledOffset = .zero
    }

    private func load() async {
        failed = false
        if let hit = ChapterImageLoader.shared.cached(address) {
            image = hit
            return
        }
        let loaded = await ChapterImageLoader.shared.load(address, source: source, referer: referer)
        image = loaded
        failed = loaded == nil
    }
}
