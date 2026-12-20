import Foundation

/// A system text-to-speech voice, as plain data (the app fills it from `AVSpeechSynthesisVoice`;
/// keeping AVFoundation out of here keeps the list logic testable on any platform).
public struct ReadAloudVoice: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// BCP-47, e.g. "zh-CN", "zh-HK", "en-US".
    public var language: String
    /// `AVSpeechSynthesisVoiceQuality` raw value: 1 默认, 2 增强, 3 高级.
    public var quality: Int

    public init(id: String, name: String, language: String, quality: Int) {
        self.id = id
        self.name = name
        self.language = language
        self.quality = quality
    }
}

/// How the 朗读声音 picker lists the installed system voices: Chinese first (普通话 / 台湾国语 /
/// 粤语), the better-sounding 增强 / 高级 voices at the top of each group.
public enum ReadAloudVoiceCatalog {
    public struct Group: Equatable, Sendable, Identifiable {
        public var title: String
        public var voices: [ReadAloudVoice]
        public var id: String { title }
    }

    private static let chineseOrder = ["zh-CN", "zh-TW", "zh-HK"]

    public static func isChinese(_ language: String) -> Bool {
        language.lowercased().hasPrefix("zh") || language.lowercased().hasPrefix("yue")
    }

    public static func languageLabel(_ language: String) -> String {
        let code = language.replacingOccurrences(of: "_", with: "-")
        switch code.lowercased() {
        case "zh-cn", "zh-hans", "zh-hans-cn": return "普通话（中国大陆）"
        case "zh-tw", "zh-hant-tw": return "国语（台湾）"
        case "zh-hk", "yue-hk", "yue", "zh-hant-hk": return "粤语（香港）"
        default: break
        }
        let prefix = code.split(separator: "-").first.map(String.init)?.lowercased() ?? code
        let names = ["en": "英语", "ja": "日语", "ko": "韩语", "fr": "法语", "de": "德语", "es": "西班牙语",
                     "ru": "俄语", "it": "意大利语", "pt": "葡萄牙语", "th": "泰语", "vi": "越南语"]
        if let name = names[prefix] { return "\(name)（\(code)）" }
        return code
    }

    public static func qualityLabel(_ quality: Int) -> String? {
        switch quality {
        case 3: return "高级"
        case 2: return "增强"
        default: return nil
        }
    }

    /// Voices grouped by language: Chinese variants first, then (when asked) the rest by language.
    public static func groups(_ voices: [ReadAloudVoice], includeOtherLanguages: Bool) -> [Group] {
        let shown = voices.filter { includeOtherLanguages || isChinese($0.language) }
        let byLanguage = Dictionary(grouping: shown) { languageLabel($0.language) }
        func rank(_ title: String) -> (Int, String) {
            guard let sample = byLanguage[title]?.first else { return (99, title) }
            let code = sample.language.replacingOccurrences(of: "_", with: "-")
            if let index = chineseOrder.firstIndex(where: { $0.caseInsensitiveCompare(code) == .orderedSame }) {
                return (index, title)
            }
            return (isChinese(sample.language) ? 3 : 10, title)
        }
        return byLanguage.keys.sorted { rank($0) < rank($1) }.map { title in
            Group(title: title, voices: (byLanguage[title] ?? []).sorted {
                $0.quality != $1.quality ? $0.quality > $1.quality : $0.name.localizedCompare($1.name) == .orderedAscending
            })
        }
    }

    /// The voice to speak with: the chosen one when it's still installed, otherwise `nil`
    /// (the caller then uses the system's default 普通话 voice).
    public static func resolve(selected identifier: String, in voices: [ReadAloudVoice]) -> ReadAloudVoice? {
        guard !identifier.isEmpty else { return nil }
        return voices.first { $0.id == identifier }
    }

    /// Pitch is stored as-is but spoken within AVSpeechUtterance's 0.5...2.0 range.
    public static func clampedPitch(_ value: Double) -> Double {
        min(max(value, 0.5), 2.0)
    }
}
