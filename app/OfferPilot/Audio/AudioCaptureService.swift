import AVFoundation
import CoreAudio
import Observation

/// 收到一块音频时的回调：缓冲只在回调内有效，time 是它在整场面试里的时间
typealias AudioSink = @Sendable (_ buffer: AVAudioPCMBuffer, _ time: TimeInterval) -> Void

/// 双轨采集总控：会议声音（对方）+ 麦克风（自己），录到同一个文件夹
@MainActor
@Observable
final class AudioCaptureService {
    static let shared = AudioCaptureService()

    private(set) var isRunning = false
    private(set) var meetingLevel: Float = 0
    private(set) var micLevel: Float = 0

    @ObservationIgnored private let system = SystemAudioRecorder()
    @ObservationIgnored private let mic = MicRecorder()
    @ObservationIgnored private var writers: [TrackWriter] = []
    @ObservationIgnored private var monitors = (meeting: TrackMonitor(), mic: TrackMonitor())
    @ObservationIgnored private var startedAt = Date.distantPast

    /// 开始采集：先要麦克风权限，再同时启动两路；任一路失败则全部回滚并抛错
    func start(in folder: URL, clock: SessionClock, meeting: @escaping AudioSink, mic micSink: @escaping AudioSink) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw AudioCaptureError(message: "没有麦克风权限，请到 系统设置 › 隐私与安全性 › 麦克风 打开 OfferPilot")
        }
        do {
            let monitors = (meeting: TrackMonitor(), mic: TrackMonitor())
            self.monitors = monitors
            let meetingWriter = try TrackWriter(base: folder.appendingPathComponent("meeting"), channels: 2, clock: clock)
            writers = [meetingWriter]
            let micWriter = try TrackWriter(base: folder.appendingPathComponent("mic"), channels: 1, clock: clock)
            writers.append(micWriter)

            // 每块音频：写文件 → 记状况 → 报音量 → 交给识别。音量切回主线程更新界面
            try system.start { [weak self] buffer in
                let time = meetingWriter.write(buffer), level = displayLevel(of: buffer)
                monitors.meeting.note(buffer)
                DispatchQueue.main.async { if self?.isRunning == true { self?.meetingLevel = level } }
                meeting(buffer, time)
            }
            try mic.start { [weak self] buffer in
                let time = micWriter.write(buffer), level = displayLevel(of: buffer)
                monitors.mic.note(buffer)
                DispatchQueue.main.async { if self?.isRunning == true { self?.micLevel = level } }
                micSink(buffer, time)
            }
            startedAt = .now
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    /// 停止两路采集，写完并关闭文件
    func stop() {
        system.stop()
        mic.stop()
        writers.forEach { $0.close() }
        writers = []
        isRunning = false
        meetingLevel = 0
        micLevel = 0
    }

    /// 麦克风没收到声音：没有数据、一开始就全是 0，或长时间全是 0
    /// 有过声音后放宽到 30 秒：带降噪的耳机在用户不说话时也可能输出纯静音
    var isMicMissing: Bool {
        guard isRunning else { return false }
        if monitors.mic.stalledFor > 4 { return true }
        guard let silent = monitors.mic.silentFor else { return Date.now.timeIntervalSince(startedAt) > 5 }
        return silent > 30
    }

    /// 会议声音没收到。对方不说话时本来就全是 0，所以只在「从没收到过，但有别的 App 正在放声音」时才算，
    /// 没开系统录音权限就是这种表现
    var isMeetingMissing: Bool {
        guard isRunning else { return false }
        if monitors.meeting.stalledFor > 5 { return Self.isAnyAppPlaying() }
        return monitors.meeting.silentFor == nil && Date.now.timeIntervalSince(startedAt) > 20 && Self.isAnyAppPlaying()
    }

    /// 是否有别的 App 正在输出声音
    private static func isAnyAppPlaying() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return false }
        return processes.contains { process in
            var pid: pid_t = 0, running: UInt32 = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size), runningSize = UInt32(MemoryLayout<UInt32>.size)
            address.mSelector = kAudioProcessPropertyPID
            guard AudioObjectGetPropertyData(process, &address, 0, nil, &pidSize, &pid) == noErr, pid != getpid() else { return false }
            address.mSelector = kAudioProcessPropertyIsRunningOutput
            return AudioObjectGetPropertyData(process, &address, 0, nil, &runningSize, &running) == noErr && running != 0
        }
    }
}
