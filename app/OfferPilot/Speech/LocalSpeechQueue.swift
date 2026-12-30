import AVFoundation
import Speech

/// 把一段段声音排队交给 Apple 本地识别
/// 系统同一时间只允许一个本地识别任务，第二个一开始第一个就作废；面试有两路声音，只能轮流来
/// 识别一段话大约只要它时长的 1/20，轮流也跟得上
final class LocalSpeechQueue: @unchecked Sendable {
    /// 送去识别的声音格式
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private struct Job {
        let samples: [Float]
        let done: ([RecognizedWord]) -> Void
        var attempts = 0
    }

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    // 以下状态只在 queue 上读写
    private let queue = DispatchQueue(label: "offerpilot.local-asr")
    private var jobs: [Job] = []
    private var task: SFSpeechRecognitionTask?
    private var isBusy = false
    private var isPaused: Bool

    /// paused：先只排队不识别，等 resume 再开始
    init(paused: Bool = false) {
        isPaused = paused
        // 识别结果默认回到主线程，换到后台，不受界面卡顿影响
        recognizer?.queue = OperationQueue()
    }

    /// 申请权限，并确认这台 Mac 能本地识别英文
    static func authorize() async throws {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw AudioCaptureError(message: "没有语音识别权限，请到 系统设置 › 隐私与安全性 › 语音识别 打开 OfferPilot")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw AudioCaptureError(message: "这台 Mac 暂不支持本地英文识别，请在设置里填 Deepgram Key")
        }
    }

    func resume() {
        queue.async {
            self.isPaused = false
            self.runNext()
        }
    }

    /// 排队识别一段说完的话；没听出内容时返回空数组。词的时间从这段声音的开头算起
    func submit(_ samples: [Float], done: @escaping ([RecognizedWord]) -> Void) {
        queue.async {
            self.jobs.append(Job(samples: samples, done: done))
            self.runNext()
        }
    }

    /// 识别还没说完的话，只在空闲时做，不耽误已经说完的；没空时返回 nil
    func submitIfIdle(_ samples: [Float], done: @escaping ([RecognizedWord]?) -> Void) {
        queue.async {
            guard !self.isBusy, !self.isPaused, self.jobs.isEmpty else { return done(nil) }
            self.jobs.append(Job(samples: samples, done: done))
            self.runNext()
        }
    }

    private func runNext() {
        guard !isBusy, !isPaused, !jobs.isEmpty else { return }
        isBusy = true
        run(jobs.removeFirst())
    }

    private func run(_ job: Job) {
        guard let recognizer, let buffer = Self.buffer(job.samples) else { return finish(job, with: []) }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation

        var words: [RecognizedWord] = [], isDone = false
        // 只收尾一次：正常结束、出错、超时都走这里
        let end: (Bool) -> Void = { [weak self] shouldRetry in
            guard let self, !isDone else { return }
            isDone = true
            self.task?.cancel()
            self.task = nil
            // 被别的 App 的听写挤掉时会中途失败，稍等再试
            if shouldRetry, job.attempts < 3 {
                var next = job
                next.attempts += 1
                self.queue.asyncAfter(deadline: .now() + 0.5) { self.run(next) }
            } else {
                self.finish(job, with: words)
            }
        }
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.queue.async {
                guard !isDone else { return }
                if let result {
                    // 声音里有停顿时会分几次返回，每次是新的一段
                    words += result.bestTranscription.segments.flatMap(Self.words)
                    if result.isFinal { end(false) }
                } else if let error {
                    // 1110 是没听到说话，不用重试
                    end((error as NSError).code != 1110)
                }
            }
        }
        request.append(buffer)
        request.endAudio()
        // 正常不到 1 秒；一直没有回应就放弃这次，免得后面全堵住
        queue.asyncAfter(deadline: .now() + 15) { end(true) }
    }

    private func finish(_ job: Job, with words: [RecognizedWord]) {
        job.done(words)
        isBusy = false
        runNext()
    }

    /// 苹果有时把两三个词并成一个结果，拆开并平分时间
    private static func words(_ segment: SFTranscriptionSegment) -> [RecognizedWord] {
        let parts = segment.substring.split(separator: " "), step = segment.duration / Double(max(parts.count, 1))
        return parts.enumerated().map { index, part in
            let start = segment.timestamp + step * Double(index)
            return RecognizedWord(text: String(part), start: start, end: start + step, confidence: Double(segment.confidence))
        }
    }

    private static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }
}
