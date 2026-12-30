import AVFoundation
import Speech

/// Apple 本地英文识别的流式用法：边说边出字，用于实时字幕里的面试官一路
/// 它会独占系统的本地识别，另一路要等它停了才能识别（见 LocalSpeechQueue）
/// 苹果的流式识别不会自己按句子定稿，这里用「静音 0.9 秒或一段超过 14 秒」切句：
/// 切句时把最后一次实时文本当作定稿，并重开一个新的识别任务
final class AppleSpeechRecognizer: SpeechRecognizer, @unchecked Sendable {
    let displayName = "Apple 本地识别"
    let inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    // 以下状态只在 queue 上读写；request 额外用锁，因为音频线程要读它
    private let queue = DispatchQueue(label: "offerpilot.apple-asr")
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var callbacks: RecognizerCallbacks?
    private var timer: DispatchSourceTimer?
    private var latestText = ""
    private var lastChange = Date()
    private var segmentStart = Date()
    /// 最近一块声音在整场面试里的时间（用 lock 保护），以及这段话开始的时间
    private var audioTime: TimeInterval = 0
    private var textStart: TimeInterval?
    // 每开一个新任务就 +1，用来丢弃旧任务迟到的回调
    private var generation = 0

    // 中文已经边说边翻，不靠切句提速；切得太勤会把一句话拦腰截断，译文变差
    private static let silenceToFinalize: TimeInterval = 0.9
    private static let maxSegment: TimeInterval = 14

    /// 申请语音识别权限并开始第一段识别
    func start(callbacks: RecognizerCallbacks) async throws {
        try await LocalSpeechQueue.authorize()
        queue.sync {
            self.callbacks = callbacks
            self.startSegment()
            // 每 0.2 秒检查一次是否该切句
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.2, repeating: 0.2)
            timer.setEventHandler { [weak self] in self?.checkSegmentEnd() }
            timer.resume()
            self.timer = timer
        }
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        lock.lock()
        audioTime = time
        let current = request
        lock.unlock()
        current?.append(buffer)
    }

    /// 停止识别；正说到一半的话按现有内容定稿
    func stop() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.emitLatest()
                self.shutdown()
                done.resume()
            }
        }
    }

    private func shutdown() {
        generation += 1
        timer?.cancel()
        timer = nil
        task?.cancel()
        task = nil
        lock.lock()
        request?.endAudio()
        request = nil
        lock.unlock()
        callbacks = nil
    }

    /// 开一个新的识别任务（在 queue 上调用）
    private func startSegment() {
        guard let recognizer else { return }
        generation += 1
        let currentGeneration = generation

        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        newRequest.shouldReportPartialResults = true
        newRequest.requiresOnDeviceRecognition = true
        newRequest.taskHint = .dictation
        latestText = ""
        textStart = nil
        segmentStart = Date()
        lastChange = Date()

        task = recognizer.recognitionTask(with: newRequest) { [weak self] result, error in
            self?.queue.async {
                self?.handle(result: result, error: error, generation: currentGeneration)
            }
        }
        lock.lock()
        request = newRequest
        lock.unlock()
    }

    /// 处理识别回调：更新实时文本；任务自然结束或出错时定稿 / 重开
    private func handle(result: SFSpeechRecognitionResult?, error: Error?, generation: Int) {
        guard generation == self.generation, callbacks != nil else { return }

        if let result {
            let text = result.bestTranscription.formattedString
            if text != latestText {
                // 苹果的实时结果不带可靠的时间：第一个字出来时往前推一点，当作开口的时间
                if textStart == nil { textStart = max(0, lock.withLock { audioTime } - 0.8) }
                latestText = text
                lastChange = Date()
                callbacks?.onPartial(text)
            }
            if result.isFinal {
                finalizeSegment()
            }
            return
        }

        if error != nil {
            // 静音太久或单段超时时苹果会报错结束任务：有内容就定稿，没内容稍等再重开，避免空转
            if latestText.trimmed.isEmpty {
                self.generation += 1
                queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, self.callbacks != nil else { return }
                    self.startSegment()
                }
            } else {
                finalizeSegment()
            }
        }
    }

    /// 定时检查：静音够久或这段太长就切句
    private func checkSegmentEnd() {
        guard !latestText.trimmed.isEmpty else { return }
        let now = Date()
        if now.timeIntervalSince(lastChange) >= Self.silenceToFinalize
            || now.timeIntervalSince(segmentStart) >= Self.maxSegment {
            finalizeSegment()
        }
    }

    /// 把当前实时文本作为定稿发出去，并重开新任务
    private func finalizeSegment() {
        emitLatest()
        task?.cancel()
        lock.lock()
        request?.endAudio()
        lock.unlock()
        startSegment()
    }

    /// 把当前文本当作一句话交出去
    private func emitLatest() {
        let text = latestText.trimmed, now = lock.withLock { audioTime }
        guard !text.isEmpty else { return }
        callbacks?.onFinal(RecognizedLine(text: text, start: textStart ?? now, end: now))
        latestText = ""
    }
}
