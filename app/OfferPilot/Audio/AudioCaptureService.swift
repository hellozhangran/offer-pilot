import AVFoundation
import AppKit
import Observation

/// 双轨采集总控：会议声音（对方）+ 麦克风（自己），每次采集存到一个带时间戳的文件夹
@MainActor
@Observable
final class AudioCaptureService {
    static let shared = AudioCaptureService()

    private(set) var isRunning = false
    private(set) var meetingLevel: Float = 0
    private(set) var micLevel: Float = 0
    private(set) var errorMessage: String?
    private(set) var sessionFolder: URL?

    private let system = SystemAudioRecorder()
    private let mic = MicRecorder()

    /// 开始采集：先要麦克风权限，再同时启动两路；任一路失败则全部回滚
    /// meetingSink 会在音频线程同步收到每块会议音频（缓冲只在回调内有效）
    @discardableResult
    func start(meetingSink: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil) async -> Bool {
        guard !isRunning else { return true }
        errorMessage = nil

        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            errorMessage = "没有麦克风权限，请到 系统设置 › 隐私与安全性 › 麦克风 打开 OfferPilot"
            return false
        }

        do {
            let folder = try Self.makeSessionFolder()
            // 音量回调来自音频线程，切回主线程更新界面
            try system.start(
                recordingTo: folder.appendingPathComponent("meeting"),
                onLevel: { [weak self] level in DispatchQueue.main.async { self?.meetingLevel = level } },
                onBuffer: meetingSink
            )
            try mic.start(recordingTo: folder.appendingPathComponent("mic")) { [weak self] level in
                DispatchQueue.main.async { self?.micLevel = level }
            }
            sessionFolder = folder
            isRunning = true
            return true
        } catch {
            system.stop()
            mic.stop()
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// 停止两路采集，文件随之写完关闭
    func stop() {
        system.stop()
        mic.stop()
        isRunning = false
        meetingLevel = 0
        micLevel = 0
    }

    /// 在 Finder 中打开本次录音文件夹
    func revealSessionFolder() {
        guard let sessionFolder else { return }
        NSWorkspace.shared.activateFileViewerSelecting([sessionFolder])
    }

    /// 创建 ~/Library/Application Support/OfferPilot/Recordings/<时间戳>/
    private static func makeSessionFolder() throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let folder = URL.applicationSupportDirectory
            .appendingPathComponent("OfferPilot/Recordings", isDirectory: true)
            .appendingPathComponent(formatter.string(from: .now), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
