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
/// 输出设备或采样率变化时自动重建：蓝牙耳机一开麦克风就会从 44.1kHz 切到 16kHz 通话模式，
/// 沿用旧格式会把声音当成 2.8 倍速，识别引擎完全听不懂
final class SystemAudioRecorder {
    /// 建立采集时的输出设备状态，用来判断是否需要重建
    private struct OutputState: Equatable {
        let uid: String
        let sampleRate: Double
    }

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private var outputState: OutputState?
    private var tapSampleRate: Double = 0
    private var watcher: DispatchSourceTimer?
    private var onLevel: (@Sendable (Float) -> Void)?
    private var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    /// 音频回调队列
    private let queue = DispatchQueue(label: "offerpilot.system-audio", qos: .userInitiated)
    /// 控制队列：启动、停止、重建都在这里串行执行，上面的状态只在此队列读写
    private let control = DispatchQueue(label: "offerpilot.system-audio.control", qos: .userInitiated)

    /// 录音文件固定用 48kHz 立体声，采集格式中途变化也能接着写同一个文件
    private static let fileFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    /// 检查输出设备是否变化的间隔（秒）
    private static let watchInterval = 0.5

    /// 开始采集：录音写到 base（自动加扩展名），每个缓冲块回调一次音量，并同步交给 onBuffer（供识别引擎使用）
    func start(
        recordingTo base: URL,
        onLevel: @escaping @Sendable (Float) -> Void,
        onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil
    ) throws {
        try control.sync {
            self.onLevel = onLevel
            self.onBuffer = onBuffer
            do {
                file = try makeRecordingFile(base: base, format: Self.fileFormat)
                try build()
            } catch {
                shutdown()
                throw error
            }

            let timer = DispatchSource.makeTimerSource(queue: control)
            timer.schedule(deadline: .now() + Self.watchInterval, repeating: Self.watchInterval)
            timer.setEventHandler { [weak self] in self?.rebuildIfOutputChanged() }
            timer.resume()
            watcher = timer
        }
    }

    /// 停止采集并关闭录音文件
    func stop() {
        control.sync { shutdown() }
    }

    /// 停止监视、释放采集资源和文件（在 control 队列调用）
    private func shutdown() {
        watcher?.cancel()
        watcher = nil
        teardown()
        file = nil
        onLevel = nil
        onBuffer = nil
    }

    /// 输出设备或采样率和建立时不同就重建；重建失败（如蓝牙正在切换）留到下一轮再试
    private func rebuildIfOutputChanged() {
        let current = try? Self.currentOutputState()
        let tapRate = try? Self.tapFormat(tapID).mSampleRate
        if let current, current == outputState, tapRate == tapSampleRate { return }
        teardown()
        onLevel?(0)
        do { try build() } catch { teardown() }
    }

    /// 按当前输出设备建立 Tap、聚合设备和 IO 回调（在 control 队列调用）
    private func build() throws {
        // 先记下设备状态再建 Tap：建立途中设备又变了，下一轮检查能发现
        let state = try Self.currentOutputState()

        // 全局 Tap：抓所有进程的声音（我们自己不发声，排除列表留空）；不静音原声
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        try checkStatus(AudioHardwareCreateProcessTap(description, &tapID), "创建 Process Tap")

        // 聚合设备以当前默认输出设备为时钟主设备，Tap 作为它的输入
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "OfferPilot Meeting Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: state.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: state.uid]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        try checkStatus(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "创建聚合设备")

        var streamDescription = try Self.tapFormat(tapID)
        guard let format = AVAudioFormat(streamDescription: &streamDescription),
              let fileConverter = AudioDownsampler(from: format, to: Self.fileFormat) else {
            throw AudioCaptureError(message: "不支持的会议音频格式")
        }

        // IO 回调：把输入缓冲包成 AVAudioPCMBuffer（不拷贝）写文件、算音量、交给识别
        // file 弱引用：停止时 recorder 释放文件即可触发写完收尾（m4a 需要）
        let onLevel = self.onLevel
        let onBuffer = self.onBuffer
        try checkStatus(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak file] _, inputData, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil) else { return }
            if let converted = fileConverter.convert(buffer) { try? file?.write(from: converted) }
            onLevel?(displayLevel(of: buffer))
            onBuffer?(buffer)
        }, "注册会议音频回调")
        try checkStatus(AudioDeviceStart(aggregateID, procID), "启动会议音频采集")
        outputState = state
        tapSampleRate = format.sampleRate
    }

    /// 按创建的逆序释放所有 CoreAudio 资源（在 control 队列调用）
    private func teardown() {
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
        outputState = nil
        tapSampleRate = 0
    }

    /// 读取系统当前默认输出设备的 UID 和采样率
    private static func currentOutputState() throws -> OutputState {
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
        let deviceUID = uid.takeRetainedValue() as String

        var sampleRate: Double = 0
        size = UInt32(MemoryLayout<Double>.size)
        address.mSelector = kAudioDevicePropertyNominalSampleRate
        try checkStatus(AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &sampleRate), "读取输出设备采样率")
        return OutputState(uid: deviceUID, sampleRate: sampleRate)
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
