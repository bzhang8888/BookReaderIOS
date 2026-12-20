import SwiftUI
import UIKit
import CoreText
import BookSourceModel

/// Reading font -- the reference app's 「系统」 button in its settings panel. iOS ships a set of
/// Chinese fonts as free on-demand system downloads (宋体/楷体/圆体/隶书/行楷/魏碑/...); picking one
/// downloads it once through CoreText, after which it's available like any built-in font. Stored
/// by family name; "" is the system font.
enum ReaderFontOption: String, CaseIterable, Identifiable {
    case system = ""
    case songti = "Songti SC"
    case kaiti = "Kaiti SC"
    case yuanti = "Yuanti SC"
    case libian = "Libian SC"
    case xingkai = "Xingkai SC"
    case weibei = "Weibei SC"
    case wawati = "Wawati SC"
    case hannotate = "Hannotate SC"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "系统"
        case .songti: return "宋体"
        case .kaiti: return "楷体"
        case .yuanti: return "圆体"
        case .libian: return "隶书"
        case .xingkai: return "行楷"
        case .weibei: return "魏碑"
        case .wawati: return "娃娃体"
        case .hannotate: return "手札体"
        }
    }

    static func displayName(for family: String) -> String {
        ReaderFontOption(rawValue: family)?.displayName ?? family
    }

    static func isInstalled(_ family: String) -> Bool {
        family.isEmpty || UIFont.familyNames.contains(family)
    }

    /// The font pagination measures with -- falls back to the system font until a downloadable
    /// family has actually been activated, so measuring and drawing always agree.
    /// `weight` defaults to the reader's 字重 setting, so every measuring and drawing call site uses
    /// the same weight.
    static func uiFont(_ family: String, size: CGFloat, weight: ReaderTextWeight = ReaderTypography.weight) -> UIFont {
        let uiWeight = ReaderTypography.uiWeight(weight)
        guard !family.isEmpty, UIFont.familyNames.contains(family) else { return .systemFont(ofSize: size, weight: uiWeight) }
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: family,
            .traits: [UIFontDescriptor.TraitKey.weight: uiWeight],
        ])
        return UIFont(descriptor: descriptor, size: size)
    }

    static func font(_ family: String, size: CGFloat, weight: ReaderTextWeight = ReaderTypography.weight) -> Font {
        Font(uiFont(family, size: size, weight: weight) as CTFont)
    }

    /// Downloads (first time) or re-activates (every launch -- downloaded system fonts aren't
    /// registered automatically) a font family. `progress` gets 0...1 while downloading.
    static func ensureAvailable(_ family: String, progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> Bool {
        if isInstalled(family) { return true }
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            CTFontDescriptorMatchFontDescriptorsWithProgressHandler([descriptor] as CFArray, nil) { state, info in
                let dict = info as NSDictionary
                switch state {
                case .downloading:
                    if let percent = dict[kCTFontDescriptorMatchingPercentage as String] as? Double {
                        progress(percent / 100)
                    }
                case .didFinish:
                    once.run { continuation.resume(returning: true) }
                case .didFailWithError:
                    once.run { continuation.resume(returning: false) }
                default:
                    break
                }
                return true
            }
        }
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ body: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            body()
        }
    }
}

/// 背景图片: a photo of the user's choosing as the reading background, instead of a flat theme
/// colour. Stored as one JPEG in Application Support; `ReaderSettingsKey.backgroundImageStamp`
/// (0 = none) changes on every new pick so views reload it.
enum ReaderBackgroundImage {
    private static var cache: (stamp: Double, image: UIImage)?

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("reader_background.jpg")
    }

    /// Saves a picked image (downscaled to screen-ish size) and returns the new stamp.
    static func save(_ data: Data) -> Double? {
        guard let image = UIImage(data: data) else { return nil }
        let maxSide: CGFloat = 2400
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let target = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: target).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.85),
              (try? jpeg.write(to: fileURL, options: .atomic)) != nil else { return nil }
        let stamp = Date().timeIntervalSince1970
        cache = (stamp, resized)
        return stamp
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        cache = nil
    }

    static func image(stamp: Double) -> UIImage? {
        guard stamp > 0 else { return nil }
        if let cache, cache.stamp == stamp { return cache.image }
        guard let image = UIImage(contentsOfFile: fileURL.path) else { return nil }
        cache = (stamp, image)
        return image
    }
}

/// The page background: the chosen photo if there is one, otherwise the theme colour.
struct ReaderBackgroundView: View {
    let color: Color
    @AppStorage(ReaderSettingsKey.backgroundImageStamp) private var stamp: Double = 0

    var body: some View {
        if let image = ReaderBackgroundImage.image(stamp: stamp) {
            GeometryReader { geo in
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            }
        } else {
            color
        }
    }
}

/// The four line/paragraph-spacing presets in the reference app's settings panel (compact →
/// loose), each drawn as a little stack of lines.
enum ReaderSpacingPreset: CaseIterable, Identifiable {
    case compact, standard, relaxed, loose

    var id: Self { self }

    var lineSpacing: Double {
        switch self {
        case .compact: return 4
        case .standard: return 8
        case .relaxed: return 12
        case .loose: return 18
        }
    }

    var paragraphSpacing: Double {
        switch self {
        case .compact: return 4
        case .standard: return 8
        case .relaxed: return 16
        case .loose: return 24
        }
    }

    var lineCount: Int {
        switch self {
        case .compact: return 5
        case .standard: return 4
        case .relaxed: return 3
        case .loose: return 3
        }
    }

    var gap: CGFloat {
        switch self {
        case .compact: return 2
        case .standard: return 3
        case .relaxed: return 4
        case .loose: return 6
        }
    }
}

/// 导入字体: font files the user picked from 文件 (.ttf/.otf/.ttc), copied into Application Support
/// and registered for this process -- again on every launch, since process-scoped registrations
/// don't persist. Each shows up in the reader's 字体 menu under its family name.
enum ReaderCustomFonts {
    private static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    enum ImportError: LocalizedError {
        case unreadable, notAFont, registrationFailed(String)
        var errorDescription: String? {
            switch self {
            case .unreadable: return "读取不了这个文件"
            case .notAFont: return "这个文件不是可用的字体（支持 ttf / otf / ttc）"
            case .registrationFailed(let reason): return "字体注册失败：\(reason)"
            }
        }
    }

    /// Family names of every imported font, sorted.
    static func families() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return Array(Set(files.compactMap(familyName(of:)))).sorted()
    }

    /// Registers every imported font file -- call once at launch.
    static func registerAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }

    /// Copies a picked file in, registers it, and returns its family name.
    static func importFont(from source: URL) throws -> String {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: source) else { throw ImportError.unreadable }
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        try? FileManager.default.removeItem(at: destination)
        guard (try? data.write(to: destination, options: .atomic)) != nil else { throw ImportError.unreadable }
        guard let family = familyName(of: destination) else {
            try? FileManager.default.removeItem(at: destination)
            throw ImportError.notAFont
        }
        if !UIFont.familyNames.contains(family) {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(destination as CFURL, .process, &error) {
                let reason = error?.takeRetainedValue().localizedDescription ?? "未知原因"
                // Already registered under the same name counts as success.
                if !UIFont.familyNames.contains(family) {
                    try? FileManager.default.removeItem(at: destination)
                    throw ImportError.registrationFailed(reason)
                }
            }
        }
        return family
    }

    /// Unregisters and deletes every file of this family.
    static func remove(family: String) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where familyName(of: file) == family {
            CTFontManagerUnregisterFontsForURL(file as CFURL, .process, nil)
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func familyName(of file: URL) -> String? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first else { return nil }
        return CTFontDescriptorCopyAttribute(first, kCTFontFamilyNameAttribute) as? String
    }
}

/// 字距 / 字重 / 两端对齐 -- read straight from the settings so the paginator and every paragraph
/// view agree without threading three more values through each call.
enum ReaderTypography {
    static var letterSpacing: CGFloat {
        CGFloat(ReaderLetterSpacing.clamped(UserDefaults.standard.double(forKey: ReaderSettingsKey.letterSpacing)))
    }

    static var weight: ReaderTextWeight {
        ReaderTextWeight(stored: UserDefaults.standard.string(forKey: ReaderSettingsKey.fontWeight))
    }

    /// Default on, like Legado's 两端对齐.
    static var justified: Bool {
        UserDefaults.standard.object(forKey: ReaderSettingsKey.justifyText) as? Bool ?? true
    }

    static func uiWeight(_ weight: ReaderTextWeight) -> UIFont.Weight {
        switch weight {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .bold: return .bold
        }
    }
}
