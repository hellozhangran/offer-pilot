import AVFoundation
import CoreAudio

/// 采集错误，带中文说明
struct AudioCaptureError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 检查 CoreAudio 返回码，非 0 直接抛错
func checkStatus(_ status: OSStatus, _ step: String) throws {
    guard status == noErr else {
        throw AudioCaptureError(message: "\(step)失败（OSStatus \(status)）")
    }
}

/// 计算一段音频的音量，映射到 0~1 供界面电平条显示（-50dB 以下算 0）
func displayLevel(of buffer: AVAudioPCMBuffer) -> Float {
    guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
    let frames = Int(buffer.frameLength)
    // 交错格式下第 0 声道的采样间隔是声道数，非交错为 1
    let stride = buffer.stride
    var sum: Float = 0
    for i in 0..<frames {
        let sample = data[0][i * stride]
        sum += sample * sample
    }
    let rms = (sum / Float(frames)).squareRoot()
    let db = 20 * log10(max(rms, 1e-6))
    return max(0, min(1, (db + 50) / 50))
}

/// 会议声音采集：用 macOS 14.2+ 的 Process Tap 抓系统里所有 App 的播放声音并写入文件
/// 流程：创建 Tap → 建一个包含 Tap 的私有聚合设备 → 在聚合设备上注册 IO 回调读数据
final class SystemAudioRecorder {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private let queue = DispatchQueue(label: "offerpilot.system-audio", qos: .userInitiated)

    /// 开始采集：录音写到 base（自动加扩展名），每个缓冲块回调一次音量，并同步交给 onBuffer（供识别引擎使用）
    func start(
        recordingTo base: URL,
        onLevel: @escaping @Sendable (Float) -> Void,
        onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil
    ) throws {
        do {
            // 全局 Tap：抓所有进程的声音（我们自己不发声，排除列表留空）；不静音原声
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            description.uuid = UUID()
            description.muteBehavior = .unmuted
            description.isPrivate = true
            try checkStatus(AudioHardwareCreateProcessTap(description, &tapID), "创建 Process Tap")

            // 聚合设备以当前默认输出设备为时钟主设备，Tap 作为它的输入
            let outputUID = try Self.defaultOutputDeviceUID()
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "OfferPilot Meeting Tap",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                ]],
            ]
            try checkStatus(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "创建聚合设备")

            var streamDescription = try Self.tapFormat(tapID)
            guard let format = AVAudioFormat(streamDescription: &streamDescription) else {
                throw AudioCaptureError(message: "不支持的会议音频格式")
            }
            let file = try makeRecordingFile(base: base, format: format)
            self.file = file

            // IO 回调：把输入缓冲包成 AVAudioPCMBuffer（不拷贝）写文件、算音量、交给识别
            // file 弱引用：停止时 recorder 释放文件即可触发写完收尾（m4a 需要）
            try checkStatus(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak file] _, inputData, _, _, _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil) else { return }
                try? file?.write(from: buffer)
                onLevel(displayLevel(of: buffer))
                onBuffer?(buffer)
            }, "注册会议音频回调")
            try checkStatus(AudioDeviceStart(aggregateID, procID), "启动会议音频采集")
        } catch {
            stop()
            throw error
        }
    }

    /// 停止采集并按创建的逆序释放所有 CoreAudio 资源
    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        file = nil
    }

    /// 读取系统当前默认输出设备的 UID
    private static func defaultOutputDeviceUID() throws -> String {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        try checkStatus(
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID),
            "读取默认输出设备"
        )

        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        try checkStatus(AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid), "读取输出设备 UID")
        guard let uid else { throw AudioCaptureError(message: "输出设备 UID 为空") }
        return uid.takeRetainedValue() as String
    }

    /// 读取 Tap 输出的音频格式
    private static func tapFormat(_ tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        try checkStatus(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format), "读取 Tap 音频格式")
        return format
    }
}
