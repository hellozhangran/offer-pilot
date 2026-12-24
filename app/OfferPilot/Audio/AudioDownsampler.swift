import AVFoundation

/// 音频格式转换：把采集到的原始格式（如 48kHz 立体声 float）转成识别引擎要的格式（如 16kHz 单声道）
/// 必须在采集回调里同步调用：输入缓冲只在回调期间有效
final class AudioDownsampler {
    let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter

    init?(from input: AVAudioFormat, to output: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: input, to: output) else { return nil }
        // 多声道转单声道时混音，而不是只取第一个声道
        converter.downmix = true
        self.converter = converter
        self.outputFormat = output
    }

    /// 转换一块音频，返回新分配的缓冲；无输出时返回 nil
    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }

        // 输入块只喂一次；之后告诉转换器「暂时没数据」，保持流式状态而不是结束流
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }
}

/// 创建录音文件：优先 AAC（.m4a），编码器不支持该格式时退回 WAV
/// 不指定码率：蓝牙耳机麦克风常是 16/24kHz 单声道，固定 96kbps 会超上限导致编码器创建失败
func makeRecordingFile(base: URL, format: AVAudioFormat) throws -> AVAudioFile {
    let aacSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: format.sampleRate,
        AVNumberOfChannelsKey: min(format.channelCount, 2),
    ]
    if format.channelCount <= 2,
       let file = try? AVAudioFile(
           forWriting: base.appendingPathExtension("m4a"),
           settings: aacSettings,
           commonFormat: format.commonFormat,
           interleaved: format.isInterleaved
       ) {
        return file
    }
    return try AVAudioFile(
        forWriting: base.appendingPathExtension("wav"),
        settings: format.settings,
        commonFormat: format.commonFormat,
        interleaved: format.isInterleaved
    )
}
