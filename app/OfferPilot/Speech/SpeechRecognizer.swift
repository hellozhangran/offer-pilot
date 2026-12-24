import AVFoundation

/// 识别结果回调；识别引擎可能在任意线程调用
struct RecognizerCallbacks: Sendable {
    /// 当前这句话的实时（未定稿）文本
    var onPartial: @Sendable (String) -> Void
    /// 一句话定稿
    var onFinal: @Sendable (String) -> Void
    /// 出错（连接断开、权限等）
    var onError: @Sendable (String) -> Void
}

/// 流式语音识别引擎的统一接口：Deepgram（云端）/ Apple（本地）
protocol SpeechRecognizer: AnyObject {
    /// 界面显示用的名字
    var displayName: String { get }
    /// 引擎要求的输入音频格式，采集端据此转换
    var inputFormat: AVAudioFormat { get }
    /// 建立连接 / 申请权限，失败抛错
    func start(callbacks: RecognizerCallbacks) async throws
    /// 送入一块已转换成 inputFormat 的音频；在音频线程调用
    func append(_ buffer: AVAudioPCMBuffer)
    /// 停止识别并释放资源
    func stop()
}

/// 会议音频 → 识别引擎的桥：在音频线程把原始缓冲转换格式后送进引擎
/// 只在采集回调所在的串行队列上使用，所以标记为 @unchecked Sendable
final class MeetingAudioFeeder: @unchecked Sendable {
    private let recognizer: SpeechRecognizer
    private var downsampler: AudioDownsampler?
    private var sourceFormat: AVAudioFormat?

    init(recognizer: SpeechRecognizer) {
        self.recognizer = recognizer
    }

    /// 首次收到音频或格式变化（如蓝牙耳机切换模式）时按实际格式创建转换器，之后每块转换后送入引擎
    func feed(_ buffer: AVAudioPCMBuffer) {
        if sourceFormat != buffer.format {
            sourceFormat = buffer.format
            downsampler = AudioDownsampler(from: buffer.format, to: recognizer.inputFormat)
        }
        guard let converted = downsampler?.convert(buffer) else { return }
        recognizer.append(converted)
    }
}
