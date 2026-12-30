import AppKit
import Observation

/// 一场面试的总控：两路声音 → 各自识别 → 合成一份分清「我」和「面试官」的文稿
/// 「只记录」显示小浮条；「实时字幕」另外把面试官的话交给字幕窗翻译
@MainActor
@Observable
final class InterviewSession {
    static let shared = InterviewSession()

    enum Mode: String { case record, subtitles }
    enum Phase { case idle, starting, running, finishing }

    /// 正在说的话，给浮条显示
    struct Speech {
        let speaker: TranscriptLine.Speaker
        let text: String
        let at: Date
    }

    var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    /// 开始前选的岗位
    var job: JobReference?

    private(set) var phase = Phase.idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var speech: Speech?
    /// 正在影响记录的问题；恢复后自动消失
    private(set) var fault: String?
    /// 点了停止、等用户确认；这期间照常记录
    private(set) var isConfirmingEnd = false
    /// 开始失败、保存失败等，显示在面试页
    private(set) var errorMessage: String?

    var isRunning: Bool { phase == .running }

    @ObservationIgnored private let capture = AudioCaptureService.shared
    @ObservationIgnored private let subtitles = LiveSubtitleSession.shared
    @ObservationIgnored private let store = InterviewStore.shared
    @ObservationIgnored private var recognizers: [TranscriptLine.Speaker: SpeechRecognizer] = [:]
    /// 识别已断开的那几路
    @ObservationIgnored private var disconnected: Set<TranscriptLine.Speaker> = []
    @ObservationIgnored private var record: InterviewRecord?
    @ObservationIgnored private var clock = SessionClock()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var confirmTimeout: Task<Void, Never>?
    /// 面试官说过的话，以及我最近的话和它在文稿里的编号；用来去串音
    @ObservationIgnored private var theirLines: [RecognizedLine] = []
    @ObservationIgnored private var recentMine: [(id: UUID, line: RecognizedLine)] = []
    @ObservationIgnored private var theirPartial = ""

    private static let modeKey = "interviewMode"
    private static let confirmSeconds = 5.0

    private init() {
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(Mode.init) ?? .record
        // 记录途中直接退出 App：来不及等识别收尾，但要关好录音文件（否则放不出来），并存下已有的文稿
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { InterviewSession.shared.saveBeforeQuit() }
        }
    }

    // MARK: - 开始和结束

    func start() async {
        guard phase == .idle else { return }
        phase = .starting
        errorMessage = nil
        InterviewPlayer.shared.stop()
        reset()

        let (theirs, mine) = makeRecognizers()
        recognizers = [.interviewer: theirs, .me: mine]
        do {
            async let first: Void = theirs.start(callbacks: callbacks(for: .interviewer))
            async let second: Void = mine.start(callbacks: callbacks(for: .me))
            _ = try await (first, second)

            let folder = try InterviewStore.makeFolder()
            clock = SessionClock()
            record = InterviewRecord(folder: folder.lastPathComponent, startedAt: .now, job: job)
            let theirFeeder = AudioFeeder(recognizer: theirs), myFeeder = AudioFeeder(recognizer: mine)
            do {
                try await capture.start(
                    in: folder, clock: clock,
                    meeting: { theirFeeder.feed($0, at: $1) }, mic: { myFeeder.feed($0, at: $1) }
                )
            } catch {
                // 没录成，刚建的空文件夹不留
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        } catch {
            errorMessage = error.localizedDescription
            record = nil
            recognizers = [:]
            phase = .idle
            await theirs.stop()
            await mine.stop()
            return
        }

        phase = .running
        persist()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        switch mode {
        case .record: InterviewStripController.shared.show()
        case .subtitles:
            subtitles.start(engineName: theirs.displayName)
            SubtitlePanelController.shared.show()
        }
    }

    /// 按配置和模式选识别引擎，返回（面试官，我）
    private func makeRecognizers() -> (SpeechRecognizer, SpeechRecognizer) {
        let config = ConfigStore.shared
        if config.hasDeepgram {
            let key = config.config.deepgramKey.trimmed
            return (DeepgramRecognizer(apiKey: key), DeepgramRecognizer(apiKey: key))
        }
        // 本地识别同一时间只能跑一路。只记录时两路轮流；
        // 实时字幕要边说边出字，由面试官独占，我的话先攒着，结束后再补
        if mode == .record {
            let queue = LocalSpeechQueue()
            return (LocalSpeechRecognizer(queue: queue), LocalSpeechRecognizer(queue: queue))
        }
        return (AppleSpeechRecognizer(), LocalSpeechRecognizer(queue: LocalSpeechQueue(paused: true)))
    }

    /// 点停止：先问一句，5 秒不理就当没点过
    func requestEnd() {
        guard isRunning, !isConfirmingEnd else { return }
        isConfirmingEnd = true
        confirmTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.confirmSeconds))
            if !Task.isCancelled { self?.isConfirmingEnd = false }
        }
    }

    func cancelEnd() {
        confirmTimeout?.cancel()
        isConfirmingEnd = false
    }

    /// 确认结束：先停录音，再等识别把最后几句吐完，然后整理成文稿
    func end() async {
        guard isRunning else { return }
        cancelEnd()
        phase = .finishing
        ticker?.cancel()
        elapsed = clock.now
        capture.stop()
        fault = nil
        // 先停面试官那路：本地识别时，另一路要等它让出来才能开始补
        await recognizers[.interviewer]?.stop()
        await recognizers[.me]?.stop()
        // 识别结果是排队回到主线程的，让已经在路上的先处理完
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        if mode == .subtitles { await subtitles.stop() }

        var finished: InterviewRecord?
        if var record {
            record.duration = elapsed
            record.lines = InterviewRecord.merged(record.lines)
            do {
                try store.save(record)
                finished = record
            } catch {
                errorMessage = "保存文稿失败：\(error.localizedDescription)"
            }
        }
        if mode == .record { InterviewStripController.shared.finish(finished) }
        record = nil
        recognizers = [:]
        job = nil
        phase = .idle
        reset()
    }

    private func saveBeforeQuit() {
        guard phase == .running || phase == .finishing, var record else { return }
        capture.stop()
        record.duration = clock.now
        record.lines = InterviewRecord.merged(record.lines)
        try? store.save(record)
    }

    private func reset() {
        elapsed = 0
        speech = nil
        fault = nil
        disconnected = []
        theirLines = []
        recentMine = []
        theirPartial = ""
    }

    // MARK: - 识别结果

    /// 识别回调可能来自任意线程，统一切回主线程
    private func callbacks(for speaker: TranscriptLine.Speaker) -> RecognizerCallbacks {
        RecognizerCallbacks(
            onPartial: { [weak self] text in DispatchQueue.main.async { self?.didHear(text, from: speaker) } },
            onFinal: { [weak self] line in DispatchQueue.main.async { self?.commit(line, from: speaker) } },
            onConnection: { [weak self] isOnline in
                DispatchQueue.main.async {
                    if isOnline { self?.disconnected.remove(speaker) } else { self?.disconnected.insert(speaker) }
                }
            },
            onError: { [weak self] message in
                DispatchQueue.main.async {
                    self?.disconnected.insert(speaker)
                    self?.errorMessage = message
                }
            }
        )
    }

    /// 正在说、还没定稿的话
    private func didHear(_ text: String, from speaker: TranscriptLine.Speaker) {
        guard isRunning else { return }
        if speaker == .interviewer {
            theirPartial = text
            if mode == .subtitles { subtitles.updatePartial(text) }
        } else if isEchoNow(text) {
            return
        }
        speech = Speech(speaker: speaker, text: text, at: .now)
    }

    /// 麦克风里串进来的面试官的声音，浮条上不当成我在说话。只影响浮条，文稿由 EchoFilter.clean 逐词判断
    private func isEchoNow(_ text: String) -> Bool {
        let theirs = (theirLines.suffix(2).map(\.text) + [theirPartial]).joined(separator: " ")
        // 面试官正在说时，两路的进度不一样，放宽一些
        return EchoFilter.isEcho(text, of: theirs, atLeast: theirPartial.isEmpty ? 0.7 : 0.4)
    }

    /// 一句话定稿，写进文稿
    private func commit(_ line: RecognizedLine, from speaker: TranscriptLine.Speaker) {
        guard record != nil else { return }
        switch speaker {
        case .interviewer:
            theirPartial = ""
            theirLines.append(line)
            // 串音有时比原话先出结果，所以回头再查一遍我刚说的
            for mine in recentMine where mine.line.end > line.start - 2 {
                let cleaned = EchoFilter.clean(mine.line, against: theirLines)
                if cleaned?.text != mine.line.text { replace(mine.id, with: cleaned) }
            }
            let entry = add(TranscriptLine(speaker: .interviewer, line: line))
            if mode == .subtitles, isRunning {
                subtitles.commit(line.text) { [weak self] chinese in self?.translate(entry, chinese) }
            }
            if isRunning { speech = Speech(speaker: speaker, text: line.text, at: .now) }
        case .me:
            guard let cleaned = EchoFilter.clean(line, against: theirLines) else { return }
            // 存没去过串音的原句，之后重查时才有完整依据
            recentMine = recentMine.suffix(20) + [(add(TranscriptLine(speaker: .me, line: cleaned)), line)]
            // 串音可能比原话先定稿，这时还查不出来，先不往浮条上放
            if isRunning, !isEchoNow(cleaned.text) { speech = Speech(speaker: speaker, text: cleaned.text, at: .now) }
        }
        persist()
    }

    private func add(_ line: TranscriptLine) -> UUID {
        let index = record?.lines.lastIndex { $0.start <= line.start }.map { $0 + 1 } ?? 0
        record?.lines.insert(line, at: index)
        return line.id
    }

    private func replace(_ id: UUID, with line: RecognizedLine?) {
        guard let index = record?.lines.firstIndex(where: { $0.id == id }) else { return }
        guard let line else {
            record?.lines.remove(at: index)
            return
        }
        var entry = TranscriptLine(speaker: .me, line: line)
        entry.id = id
        record?.lines[index] = entry
    }

    private func translate(_ id: UUID, _ chinese: String) {
        guard let index = record?.lines.firstIndex(where: { $0.id == id }) else { return }
        record?.lines[index].chinese = chinese
        persist()
    }

    /// 每句都写盘，中途意外退出也不丢前面的内容
    private func persist() {
        guard var record else { return }
        record.duration = clock.now
        do { try store.save(record, listed: false) } catch { errorMessage = "保存文稿失败：\(error.localizedDescription)" }
    }

    // MARK: - 状况检查

    /// 更新计时，检查两路声音和识别是否正常
    private func tick() {
        guard isRunning else { return }
        elapsed = clock.now
        let current = !disconnected.isEmpty ? "语音识别已断开"
            : capture.isMicMissing ? "未收到麦克风声音"
            : capture.isMeetingMissing ? "未收到会议声音" : nil
        if current != fault { fault = current }
    }
}
