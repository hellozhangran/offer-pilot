import AVFoundation

/// 从开始记录算起的秒数；两路录音和文稿都用它，互相才对得上
/// systemUptime 在电脑睡眠时不走，合盖再打开不会凭空多出一大段
struct SessionClock: Sendable {
    let startedAt = ProcessInfo.processInfo.systemUptime
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime - startedAt }
}

/// 一路声音的采集状况：音频线程写，主线程读，用来判断有没有收到声音
final class TrackMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var lastBufferAt = ProcessInfo.processInfo.systemUptime
    private var lastSoundAt: TimeInterval?

    /// 收到一块音频；全是 0 说明没有真实声音（没给权限、硬件静音时就是这样）
    func note(_ buffer: AVAudioPCMBuffer) {
        let hasSound = Self.hasSound(buffer), now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            lastBufferAt = now
            if hasSound { lastSoundAt = now }
        }
    }

    /// 多久没有收到任何数据
    var stalledFor: TimeInterval { ProcessInfo.processInfo.systemUptime - lock.withLock { lastBufferAt } }
    /// 多久没有真实声音；nil 表示从来没有过
    var silentFor: TimeInterval? { lock.withLock { lastSoundAt }.map { ProcessInfo.processInfo.systemUptime - $0 } }

    private static func hasSound(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let data = buffer.floatChannelData else { return false }
        let stride = buffer.stride
        return (0..<Int(buffer.frameLength)).contains { abs(data[0][$0 * stride]) > 1e-7 }
    }
}

/// 写一路录音：统一转成固定格式，中途换设备也写进同一个文件
/// 采集断档（切换耳机、设备重建）用静音补齐，保证文件里的位置就是面试进行到的时间
final class TrackWriter: @unchecked Sendable {
    private let clock: SessionClock
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var converter: AudioDownsampler?
    private var sourceFormat: AVAudioFormat?
    private var written: AVAudioFramePosition = 0

    private static let sampleRate = 48_000.0
    /// 落后这么多才补静音；更小的差别只是回调早晚的抖动
    private static let gap = 0.25

    init(base: URL, channels: AVAudioChannelCount, clock: SessionClock) throws {
        self.clock = clock
        format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: channels)!
        file = try makeRecordingFile(base: base, format: format)
    }

    /// 写入一块音频，返回这块声音的开头在整场面试里的时间
    func write(_ buffer: AVAudioPCMBuffer) -> TimeInterval {
        lock.withLock {
            let duration = Double(buffer.frameLength) / buffer.format.sampleRate
            let lag = clock.now - duration - Double(written) / Self.sampleRate
            if lag > Self.gap { pad(seconds: lag) }
            let position = Double(written) / Self.sampleRate
            if sourceFormat != buffer.format {
                sourceFormat = buffer.format
                converter = AudioDownsampler(from: buffer.format, to: format)
            }
            if let converted = converter?.convert(buffer) { append(converted) }
            return position
        }
    }

    /// 关闭文件；m4a 要正常关闭才能播放
    func close() { lock.withLock { file = nil } }

    /// 补一段静音，分块写，避免一次占用太多内存
    private func pad(seconds: TimeInterval) {
        var remaining = AVAudioFrameCount(seconds * Self.sampleRate)
        while remaining > 0, let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000) {
            silence.frameLength = min(remaining, 48_000)
            for channel in 0..<Int(format.channelCount) {
                silence.floatChannelData![channel].update(repeating: 0, count: Int(silence.frameLength))
            }
            remaining -= silence.frameLength
            append(silence)
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let file, (try? file.write(from: buffer)) != nil else { return }
        written += AVAudioFramePosition(buffer.frameLength)
    }
}
