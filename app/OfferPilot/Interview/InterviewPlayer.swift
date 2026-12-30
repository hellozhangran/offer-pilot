import AVFoundation
import Observation

/// 回听面试录音：两路录音按同一条时间线同时放
@MainActor
@Observable
final class InterviewPlayer {
    static let shared = InterviewPlayer()

    /// 当前载入的是哪场面试
    private(set) var recordID: UUID?
    private(set) var isPlaying = false
    private(set) var time: TimeInterval = 0
    /// 这次是从哪里开始放的，复盘里用来标出是哪个时间按钮在放
    private(set) var startedFrom: TimeInterval?

    @ObservationIgnored private var players: [AVAudioPlayer] = []
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// 从某个时间开始放；until 有值时放到那里就停。没有录音文件时返回 false
    @discardableResult
    func play(_ record: InterviewRecord, from start: TimeInterval, until end: TimeInterval? = nil) -> Bool {
        // 记录进行中不放，否则回听的声音会被录进新的面试
        guard InterviewSession.shared.phase == .idle, load(record) else { return false }
        players.forEach { $0.pause() }
        let begin = min(max(0, start), length)
        // 约定同一时刻开始，两路才不会错开；较短的那路放完就不再出声
        let at = (players.first?.deviceCurrentTime ?? 0) + 0.05
        for player in players where begin < player.duration {
            player.currentTime = begin
            player.play(atTime: at)
        }
        startedFrom = start
        time = begin
        isPlaying = true
        ticker?.cancel()
        ticker = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                let active = self.players.filter(\.isPlaying)
                self.time = active.map(\.currentTime).max() ?? self.time
                if active.isEmpty || self.time >= end ?? .infinity { return self.pause() }
            }
        }
        return true
    }

    func pause() {
        ticker?.cancel()
        players.forEach { $0.pause() }
        isPlaying = false
    }

    /// 拖动进度条；原来在放就接着放
    func seek(_ record: InterviewRecord, to target: TimeInterval) {
        if isPlaying, recordID == record.id {
            play(record, from: target)
        } else if load(record) {
            time = min(max(0, target), length)
        }
    }

    /// 停止并释放录音文件
    func stop() {
        pause()
        players = []
        recordID = nil
        startedFrom = nil
        time = 0
    }

    private var length: TimeInterval { players.map(\.duration).max() ?? 0 }

    private func load(_ record: InterviewRecord) -> Bool {
        if recordID == record.id, !players.isEmpty { return true }
        stop()
        players = InterviewStore.recordings(of: record).compactMap { try? AVAudioPlayer(contentsOf: $0) }
        players.forEach { $0.prepareToPlay() }
        guard !players.isEmpty else { return false }
        recordID = record.id
        return true
    }
}
