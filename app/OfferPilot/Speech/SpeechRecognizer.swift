import AVFoundation

/// 识别出的一个词；时间是它在整场面试里的位置
struct RecognizedWord: Sendable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval
    let confidence: Double
}

/// 识别定稿的一句话；Apple 本地识别给不出逐词信息，words 为空
struct RecognizedLine: Sendable {
    var text: String
    var start: TimeInterval
    var end: TimeInterval
    var words: [RecognizedWord] = []
}

/// 识别结果回调；识别引擎可能在任意线程调用
struct RecognizerCallbacks: Sendable {
    /// 当前这句话的实时（未定稿）文本
    var onPartial: @Sendable (String) -> Void
    /// 一句话定稿
    var onFinal: @Sendable (RecognizedLine) -> Void
    /// 连接断开（false）或恢复（true）
    var onConnection: @Sendable (Bool) -> Void
    /// 无法自动恢复的错误，如 Key 失效
    var onError: @Sendable (String) -> Void
}

/// 流式语音识别引擎的统一接口：Deepgram（云端）/ Apple（本地）
protocol SpeechRecognizer: AnyObject, Sendable {
    /// 界面显示用的名字
    var displayName: String { get }
    /// 引擎要求的输入音频格式，采集端据此转换
    var inputFormat: AVAudioFormat { get }
    /// 建立连接 / 申请权限，失败抛错
    func start(callbacks: RecognizerCallbacks) async throws
    /// 送入一块已转换成 inputFormat 的音频，time 是它在整场面试里的时间；在音频线程调用
    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval)
    /// 停止识别；等最后一句话出来再返回
    func stop() async
}

/// 采集音频 → 识别引擎的桥：在音频线程把原始缓冲转换格式后送进引擎
/// 只在采集回调所在的串行队列上使用，所以标记为 @unchecked Sendable
final class AudioFeeder: @unchecked Sendable {
    private let recognizer: SpeechRecognizer
    private var downsampler: AudioDownsampler?
    private var sourceFormat: AVAudioFormat?

    init(recognizer: SpeechRecognizer) {
        self.recognizer = recognizer
    }

    /// 首次收到音频或格式变化（如蓝牙耳机切换模式）时按实际格式创建转换器，之后每块转换后送入引擎
    func feed(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        if sourceFormat != buffer.format {
            sourceFormat = buffer.format
            downsampler = AudioDownsampler(from: buffer.format, to: recognizer.inputFormat)
        }
        guard let converted = downsampler?.convert(buffer) else { return }
        recognizer.append(converted, at: time)
    }
}
