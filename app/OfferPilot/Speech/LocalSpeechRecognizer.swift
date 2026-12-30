import AVFoundation

/// Apple 本地识别的一路：自己按停顿切成一句句，再排队识别；两路共用一个 LocalSpeechQueue
/// 正在说的那句每隔一秒多重新识别一次，当作实时文本
final class LocalSpeechRecognizer: SpeechRecognizer, @unchecked Sendable {
    let displayName = "Apple 本地识别"
    let inputFormat = LocalSpeechQueue.format

    private let asr: LocalSpeechQueue
    // 以下状态只在 queue 上读写
    private let queue = DispatchQueue(label: "offerpilot.local-asr.track")
    private var callbacks: RecognizerCallbacks?
    /// 还没凑满一帧的声音
    private var remainder: [Float] = []
    /// 下一帧在整场面试里的时间
    private var frameTime: TimeInterval = 0
    /// 环境噪声的音量，说话声要明显高过它
    private var noise: Float = 0.001

    /// 当前这句：声音、每帧音量、开头时间、最后一次有人声的帧
    private var frames: [[Float]] = []
    private var levels: [Float] = []
    private var startTime: TimeInterval = 0
    private var lastVoice = -1
    private var voiceCount = 0
    private var sentence = 0

    private var isPartialRunning = false
    private var nextPartialAt = Date.distantPast
    /// 已交出去、还没出结果的句子
    private var unfinished = 0
    private var stopWaiter: CheckedContinuation<Void, Never>?

    private static let frameSize = 480 // 30 毫秒
    private static let frameSeconds = 0.03
    /// 停顿这么久算一句说完
    private static let pause = Int(0.7 / frameSeconds)
    /// 句子前后各留一点，免得切掉词头词尾
    private static let margin = Int(0.3 / frameSeconds)
    /// 一直不停顿时，最长这么久就切一刀
    private static let longest = Int(15 / frameSeconds)
    /// 比这更短的声音多半是咳嗽、敲键盘
    private static let shortest = Int(0.2 / frameSeconds)
    /// 再安静的环境，低于这个音量也不算说话
    private static let quietest: Float = 0.0015

    init(queue: LocalSpeechQueue) {
        asr = queue
    }

    func start(callbacks: RecognizerCallbacks) async throws {
        try await LocalSpeechQueue.authorize()
        queue.sync { self.callbacks = callbacks }
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let samples = Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        queue.async { self.consume(samples, at: time) }
    }

    /// 停止，并等所有句子识别完
    func stop() async {
        asr.resume()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.endSentence()
                self.stopWaiter = done
                self.finishIfIdle()
            }
        }
    }

    private func finishIfIdle() {
        guard unfinished == 0, let waiter = stopWaiter else { return }
        stopWaiter = nil
        callbacks = nil
        waiter.resume()
    }

    // MARK: - 切句

    private func consume(_ samples: [Float], at time: TimeInterval) {
        guard callbacks != nil, stopWaiter == nil else { return }
        let expected = frameTime + Double(remainder.count) / 16_000
        if abs(time - expected) > 0.3 {
            // 中间断过（换耳机等），前后不能接成一句
            endSentence()
            remainder = []
            frameTime = time
        }
        remainder += samples
        while remainder.count >= Self.frameSize {
            consume(frame: Array(remainder.prefix(Self.frameSize)))
            remainder.removeFirst(Self.frameSize)
            frameTime += Self.frameSeconds
        }
        updatePartial()
    }

    private func consume(frame: [Float]) {
        let level = (frame.reduce(0) { $0 + $1 * $1 } / Float(frame.count)).squareRoot()
        // 噪声跟着最安静的时候走，环境变吵时慢慢抬高
        noise = max(min(noise * 1.002, level), 1e-5)
        let isVoice = level > max(noise * 3, Self.quietest)

        if frames.isEmpty { startTime = frameTime }
        frames.append(frame)
        levels.append(level)
        if isVoice {
            lastVoice = frames.count - 1
            voiceCount += 1
        }
        if lastVoice < 0 {
            // 还没人说话，只留开头那一点
            if frames.count > Self.margin { drop(1) }
        } else if frames.count - 1 - lastVoice >= Self.pause {
            endSentence()
        } else if frames.count >= Self.longest {
            split()
        }
    }

    /// 说得太久没停顿：在最近几秒里最安静的地方切开，后半截算下一句
    private func split() {
        let from = frames.count - Int(3 / Self.frameSeconds)
        let cut = levels[from...].indices.min { levels[$0] < levels[$1] }! + 1
        let rest = Array(frames[cut...]), restLevels = Array(levels[cut...]), restTime = startTime + Double(cut) * Self.frameSeconds
        frames = Array(frames[..<cut])
        lastVoice = min(lastVoice, cut - 1)
        endSentence()
        frames = rest
        levels = restLevels
        startTime = restTime
        lastVoice = rest.count - 1
        voiceCount = rest.count
    }

    /// 一句说完，交去识别
    private func endSentence() {
        let isSpeech = voiceCount >= Self.shortest
        let samples = isSpeech ? Array(frames.prefix(lastVoice + 1 + Self.margin).joined()) : []
        let start = startTime
        sentence += 1
        frames = []
        levels = []
        lastVoice = -1
        voiceCount = 0
        guard isSpeech else { return }
        unfinished += 1
        asr.submit(samples) { [weak self] words in
            self?.queue.async {
                guard let self else { return }
                if let line = Self.line(words, offset: start) { self.callbacks?.onFinal(line) }
                self.unfinished -= 1
                self.finishIfIdle()
            }
        }
    }

    private func drop(_ count: Int) {
        frames.removeFirst(count)
        levels.removeFirst(count)
        startTime += Double(count) * Self.frameSeconds
    }

    // MARK: - 实时文本

    private func updatePartial() {
        guard voiceCount >= Int(0.6 / Self.frameSeconds), !isPartialRunning, Date.now >= nextPartialAt else { return }
        isPartialRunning = true
        let current = sentence, begun = Date.now
        asr.submitIfIdle(Array(frames.joined())) { [weak self] words in
            self?.queue.async {
                guard let self else { return }
                self.isPartialRunning = false
                // 句子越长重识别越费时，间隔跟着拉长，不让它一直占满处理器
                self.nextPartialAt = begun + (words == nil ? 0.2 : max(1, Date.now.timeIntervalSince(begun) * 3))
                // 这句已经说完了，等定稿就行
                guard current == self.sentence, let words, let line = Self.line(words, offset: 0) else { return }
                self.callbacks?.onPartial(line.text)
            }
        }
    }

    private static func line(_ words: [RecognizedWord], offset: TimeInterval) -> RecognizedLine? {
        guard let first = words.first, let last = words.last else { return nil }
        return RecognizedLine(
            text: words.map(\.text).joined(separator: " "), start: offset + first.start, end: offset + last.end,
            words: words.map { RecognizedWord(text: $0.text, start: offset + $0.start, end: offset + $0.end, confidence: $0.confidence) }
        )
    }
}
