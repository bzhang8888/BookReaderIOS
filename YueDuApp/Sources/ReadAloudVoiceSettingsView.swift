import SwiftUI
import AVFoundation
import WebBookOrchestrator

/// 声音与音调 for 系统朗读: any installed voice -- 普通话 / 台湾国语 / 粤语, including the far more
/// natural 增强 / 高级 voices people download in iOS Settings -- plus pitch and rate, each voice
/// with a 试听 button. Changes take effect from the next paragraph read.
struct ReadAloudVoiceSettingsView: View {
    @AppStorage(ReaderSettingsKey.readAloudVoiceIdentifier) private var voiceIdentifier = ""
    @AppStorage(ReaderSettingsKey.readAloudPitch) private var pitch: Double = 1.0
    @AppStorage(ReaderSettingsKey.readAloudRate) private var rate: Double = 0.5
    @AppStorage(ReaderSettingsKey.selectedHttpTTSEngineID) private var selectedHttpTTSEngineID = ""
    @State private var showOtherLanguages = false
    @StateObject private var preview = VoicePreviewPlayer()

    private var voices: [ReadAloudVoice] { SystemVoices.all() }

    var body: some View {
        List {
            if !selectedHttpTTSEngineID.isEmpty {
                Section {
                    Text("现在用的是自定义朗读引擎，这里的设置只对「系统朗读」生效。可以在 更多设置 → 朗读引擎 里切回系统朗读。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("音调")
                        Spacer()
                        Text(String(format: "%.2f", pitch)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: $pitch, in: 0.5...2.0, step: 0.05)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("语速")
                        Spacer()
                        Text("\(Int(rate * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: $rate, in: 0.1...1.0)
                }
                if pitch != 1.0 {
                    Button("音调恢复默认") { pitch = 1.0 }
                }
            } footer: {
                Text("改动从下一段开始生效。")
            }

            Section {
                voiceRow(id: "", title: "系统默认", subtitle: "普通话")
            }

            ForEach(ReadAloudVoiceCatalog.groups(voices, includeOtherLanguages: showOtherLanguages)) { group in
                Section(group.title) {
                    ForEach(group.voices) { voice in
                        voiceRow(
                            id: voice.id, title: voice.name,
                            subtitle: ReadAloudVoiceCatalog.qualityLabel(voice.quality).map { "\($0)音质" }
                        )
                    }
                }
            }

            Section {
                Toggle("显示其他语言的声音", isOn: $showOtherLanguages)
            } footer: {
                Text("想要更自然的声音：打开 iPhone「设置 → 辅助功能 → 朗读内容 → 声音 → 中文」，下载带「增强」或「高级」的语音，下载好后回到这里就能选。")
            }
        }
        .navigationTitle("声音与音调")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { preview.stop() }
    }

    private func voiceRow(id: String, title: String, subtitle: String?) -> some View {
        HStack {
            Button {
                voiceIdentifier = id
            } label: {
                HStack {
                    Image(systemName: voiceIdentifier == id ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(voiceIdentifier == id ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        if let subtitle {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                preview.speak(voiceIdentifier: id, rate: rate, pitch: pitch)
            } label: {
                Image(systemName: preview.speakingIdentifier == id ? "speaker.wave.2.fill" : "play.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("试听")
        }
    }
}

/// The installed voices as plain data for `ReadAloudVoiceCatalog`.
enum SystemVoices {
    static func all() -> [ReadAloudVoice] {
        AVSpeechSynthesisVoice.speechVoices().map {
            ReadAloudVoice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue)
        }
    }

    /// The voice to speak with: the chosen one if it's still installed, else the default 普通话.
    static func voice(for identifier: String) -> AVSpeechSynthesisVoice? {
        if !identifier.isEmpty, let chosen = AVSpeechSynthesisVoice(identifier: identifier) { return chosen }
        return AVSpeechSynthesisVoice(language: "zh-CN")
    }

    static func displayName(for identifier: String) -> String {
        guard !identifier.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: identifier) else { return "系统默认" }
        let quality = ReadAloudVoiceCatalog.qualityLabel(voice.quality.rawValue).map { "·\($0)" } ?? ""
        return "\(voice.name)\(quality)"
    }
}

/// Speaks one sample sentence with a given voice, for 试听.
@MainActor
final class VoicePreviewPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var speakingIdentifier: String?
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(voiceIdentifier: String, rate: Double, pitch: Double) {
        synthesizer.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let voice = SystemVoices.voice(for: voiceIdentifier)
        let sample = (voice?.language.lowercased().hasPrefix("zh") ?? true)
            ? "春眠不觉晓，处处闻啼鸟。夜来风雨声，花落知多少。"
            : "The quick brown fox jumps over the lazy dog."
        let utterance = AVSpeechUtterance(string: sample)
        utterance.voice = voice
        utterance.rate = Float(rate)
        utterance.pitchMultiplier = Float(ReadAloudVoiceCatalog.clampedPitch(pitch))
        speakingIdentifier = voiceIdentifier
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        speakingIdentifier = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speakingIdentifier = nil }
    }
}
