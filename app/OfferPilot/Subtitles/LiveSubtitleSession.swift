import Foundation
import Observation

/// 一行字幕：面试官的一句英文 + 中文译文
struct SubtitleLine: Identifiable {
    let id = UUID()
    let english: String
    var chinese = ""
    var translationFailed = false
}

/// 实时字幕总控：会议声音 → 识别（Deepgram / Apple 本地）→ 每句定稿后 DeepSeek 翻译 → 字幕窗
@MainActor
@Observable
final class LiveSubtitleSession {
    static let shared = LiveSubtitleSession()

    private(set) var isRunning = false
    private(set) var isStarting = false
    private(set) var lines: [SubtitleLine] = []
    /// 正在说、还没定稿的英文
    private(set) var partial = ""
    private(set) var engineName = ""
    private(set) var errorMessage: String?

    private let capture = AudioCaptureService.shared
    private var recognizer: SpeechRecognizer?
    private var translator: DeepSeekTranslator?
    private var transcriptURL: URL?

    /// 字幕窗里最多保留的行数（再多就丢掉最早的）
    private static let maxLines = 30

    /// 开始：按配置选识别引擎 → 启动识别 → 启动双轨采集并把会议声音喂给识别 → 显示字幕窗
    func start() async {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        errorMessage = nil
        lines = []
        partial = ""

        let config = ConfigStore.shared
        let recognizer: SpeechRecognizer = config.hasDeepgram
            ? DeepgramRecognizer(apiKey: config.config.deepgramKey.trimmed)
            : AppleSpeechRecognizer()
        translator = config.hasDeepSeek
            ? DeepSeekTranslator(apiKey: config.config.deepseekKey.trimmed, model: config.config.deepseekModel.trimmed)
            : nil
        engineName = recognizer.displayName

        // 识别回调可能来自任意线程，统一切回主线程
        let callbacks = RecognizerCallbacks(
            onPartial: { [weak self] text in DispatchQueue.main.async { self?.partial = text } },
            onFinal: { [weak self] text in DispatchQueue.main.async { self?.commit(text) } },
            onError: { [weak self] message in DispatchQueue.main.async { self?.errorMessage = message } }
        )
        do {
            try await recognizer.start(callbacks: callbacks)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let feeder = MeetingAudioFeeder(recognizer: recognizer)
        guard await capture.start(meetingSink: { feeder.feed($0) }) else {
            recognizer.stop()
            errorMessage = capture.errorMessage
            return
        }

        self.recognizer = recognizer
        transcriptURL = capture.sessionFolder?.appendingPathComponent("transcript.md")
        isRunning = true
        SubtitlePanelController.shared.show()
    }

    /// 停止识别和采集；字幕窗保留最后的内容
    func stop() {
        recognizer?.stop()
        recognizer = nil
        capture.stop()
        partial = ""
        isRunning = false
    }

    /// 一句英文定稿：加一行字幕，异步翻译，译完写入逐字稿
    private func commit(_ english: String) {
        guard isRunning else { return }
        partial = ""
        let line = SubtitleLine(english: english)
        lines.append(line)
        if lines.count > Self.maxLines {
            lines.removeFirst(lines.count - Self.maxLines)
        }

        guard let translator else {
            appendTranscript(english: english, chinese: nil)
            return
        }
        // 前两句原文作为上下文，帮助翻译代词和省略
        let context = lines.dropLast().suffix(2).map(\.english)
        let id = line.id
        Task {
            do {
                let chinese = try await translator.translate(english, context: Array(context)) { [weak self] soFar in
                    DispatchQueue.main.async { self?.updateChinese(id: id, text: soFar) }
                }
                updateChinese(id: id, text: chinese)
                appendTranscript(english: english, chinese: chinese)
            } catch {
                markFailed(id: id)
                errorMessage = error.localizedDescription
                appendTranscript(english: english, chinese: nil)
            }
        }
    }

    /// 按 id 更新某一行的译文（翻译可能乱序完成，所以按 id 找）
    private func updateChinese(id: UUID, text: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        lines[index].chinese = text
    }

    private func markFailed(id: UUID) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        lines[index].translationFailed = true
    }

    /// 逐字稿追加到本次录音文件夹的 transcript.md，方便面试后复盘
    private func appendTranscript(english: String, chinese: String?) {
        guard let transcriptURL else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        var entry = "**[\(formatter.string(from: .now))]** \(english)\n"
        if let chinese { entry += "> \(chinese)\n" }
        entry += "\n"
        let data = Data(entry.utf8)
        if let handle = try? FileHandle(forWritingTo: transcriptURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: transcriptURL)
        }
    }
}
