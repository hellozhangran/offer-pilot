import Foundation
import Observation

/// 一行字幕：面试官的一句英文 + 中文译文
struct SubtitleLine: Identifiable {
    let id: UUID
    let english: String
    var chinese = ""
    var translationFailed = false
}

/// 实时字幕：把面试官的话翻成中文，供字幕窗显示；声音采集和识别由 InterviewSession 负责
@MainActor
@Observable
final class LiveSubtitleSession {
    static let shared = LiveSubtitleSession()

    private(set) var isRunning = false
    private(set) var lines: [SubtitleLine] = []
    /// 正在说的这句的 id；定稿后这行沿用它，字幕窗据此知道是同一句，不会当成新句子再滚动
    private(set) var currentID = UUID()
    /// 最新一句的 id：正在说的优先，否则是最后一条定稿
    var latestID: UUID? { partial.isEmpty ? lines.last?.id : currentID }
    /// 正在说、还没定稿的英文
    private(set) var partial = ""
    /// 正在说的这句的临时译文（边说边翻）
    private(set) var partialChinese = ""
    private(set) var engineName = ""
    private(set) var errorMessage: String?

    private var translator: DeepSeekTranslator?
    /// 还没翻完的句子数，结束时要等它们翻完
    private var pendingTranslations = 0

    // 边说边翻的状态：节流计时、正在跑的翻译任务、防抖任务、序号（丢弃过期结果）
    private var partialTask: Task<Void, Never>?
    private var partialDebounce: Task<Void, Never>?
    private var partialSource = ""
    private var partialSeq = 0
    private var lastPartialTranslateAt = Date.distantPast

    /// 字幕窗里最多保留的行数（再多就丢掉最早的）
    private static let maxLines = 30
    /// 连续说话时，至少每隔这么久把正在说的内容重翻一次
    private static let partialInterval: TimeInterval = 1.0
    /// 停顿这么久就立刻翻一次当前内容
    private static let partialPause: UInt64 = 350_000_000

    /// 开始一场新的字幕
    func start(engineName: String) {
        let config = ConfigStore.shared
        translator = config.hasDeepSeek
            ? DeepSeekTranslator(apiKey: config.config.deepseekKey.trimmed, model: config.config.deepseekModel.trimmed)
            : nil
        self.engineName = engineName
        errorMessage = nil
        lines = []
        pendingTranslations = 0
        resetPartial()
        isRunning = true
    }

    /// 停止；字幕窗保留最后的内容。最多等 5 秒，让最后几句翻完写进文稿
    func stop() async {
        resetPartial()
        isRunning = false
        let deadline = Date.now + 5
        while pendingTranslations > 0, Date.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// 实时文本更新：节流 + 防抖地触发「边说边翻」
    /// 连续说话时每 1 秒翻一次；稍一停顿（0.35 秒）立刻翻一次
    func updatePartial(_ text: String) {
        guard isRunning else { return }
        partial = text
        partialDebounce?.cancel()
        if Date().timeIntervalSince(lastPartialTranslateAt) >= Self.partialInterval {
            translatePartial()
        } else {
            partialDebounce = Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.partialPause)
                guard !Task.isCancelled else { return }
                self?.translatePartial()
            }
        }
    }

    /// 翻译当前正在说的内容；同一时间只跑一个请求，不取消在途的，
    /// 否则网络慢于翻译间隔时会一直被取消、永远出不来中文
    private func translatePartial() {
        let text = partial.trimmed
        // 太短的片段翻出来没意义，内容没变也不重复翻
        guard let translator, partialTask == nil, text != partialSource,
              text.split(separator: " ").count >= 3 else { return }
        partialSeq += 1
        let seq = partialSeq
        partialSource = text
        lastPartialTranslateAt = Date()
        let context = lines.suffix(2).map(\.english)
        partialTask = Task { [weak self] in
            let full = try? await translator.translate(text, context: Array(context)) { soFar in
                DispatchQueue.main.async {
                    // 重翻是从第一个字开始流式返回的，比已显示的短就先不换，避免闪烁
                    guard let self, seq == self.partialSeq,
                          soFar.count >= self.partialChinese.count else { return }
                    self.partialChinese = soFar
                }
            }
            // 序号变了说明这句已定稿或已停止，结果作废
            guard let self, seq == self.partialSeq else { return }
            self.partialTask = nil
            if let full, !full.isEmpty { self.partialChinese = full }
            // 翻译期间又说了新内容，按节流规则接着翻
            if self.partial.trimmed != self.partialSource { self.updatePartial(self.partial) }
        }
    }

    /// 清空边说边翻的状态，并让在途的结果作废
    private func resetPartial() {
        partialDebounce?.cancel()
        partialTask?.cancel()
        partialTask = nil
        partialSeq += 1
        partial = ""
        partialChinese = ""
        partialSource = ""
        lastPartialTranslateAt = .distantPast
    }

    /// 一句英文定稿：加一行字幕，先挂上边说边翻的临时译文，再翻整句覆盖；译完通过 onTranslated 交回去写文稿
    func commit(_ english: String, onTranslated: @escaping (String) -> Void) {
        guard isRunning else { return }
        let provisional = partialChinese
        resetPartial()
        var line = SubtitleLine(id: currentID, english: english)
        currentID = UUID()
        line.chinese = provisional
        lines.append(line)
        if lines.count > Self.maxLines {
            lines.removeFirst(lines.count - Self.maxLines)
        }

        guard let translator else { return }
        // 前两句原文作为上下文，帮助翻译代词和省略
        let context = lines.dropLast().suffix(2).map(\.english)
        let id = line.id
        pendingTranslations += 1
        Task {
            defer { pendingTranslations -= 1 }
            do {
                // 流式结果只有比临时译文长时才替换，避免整句译文从头冒字导致闪烁
                let chinese = try await translator.translate(english, context: Array(context)) { [weak self] soFar in
                    DispatchQueue.main.async {
                        guard soFar.count >= provisional.count else { return }
                        self?.updateChinese(id: id, text: soFar)
                    }
                }
                updateChinese(id: id, text: chinese)
                onTranslated(chinese)
            } catch {
                // 有临时译文就保留，没有才显示「翻译失败」
                if provisional.isEmpty { markFailed(id: id) } else { updateChinese(id: id, text: provisional) }
                errorMessage = error.localizedDescription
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
}
