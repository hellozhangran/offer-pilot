import AVFoundation
import CoreAudio

/// 麦克风采集：用 AVAudioEngine 在输入节点上挂 tap
/// 中途插拔耳机、换默认麦克风时系统会停掉引擎，这里定时检查并按新设备重建
final class MicRecorder {
    private var engine: AVAudioEngine?
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var watcher: DispatchSourceTimer?
    private var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    /// 上面的状态只在此队列读写
    private let control = DispatchQueue(label: "offerpilot.mic.control", qos: .userInitiated)

    private static let watchInterval = 1.0

    /// 开始采集，每块音频在音频线程回调一次（缓冲只在回调内有效）
    func start(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try control.sync {
            self.onBuffer = onBuffer
            do { try build() } catch {
                shutdown()
                throw error
            }
            let timer = DispatchSource.makeTimerSource(queue: control)
            timer.schedule(deadline: .now() + Self.watchInterval, repeating: Self.watchInterval)
            timer.setEventHandler { [weak self] in self?.rebuildIfNeeded() }
            timer.resume()
            watcher = timer
        }
    }

    func stop() { control.sync { shutdown() } }

    private func shutdown() {
        watcher?.cancel()
        watcher = nil
        teardown()
        onBuffer = nil
    }

    /// 引擎停了，或默认麦克风换了，就重建；失败留到下一轮再试
    private func rebuildIfNeeded() {
        if let engine, engine.isRunning, Self.defaultInput() == deviceID { return }
        teardown()
        try? build()
    }

    private func build() throws {
        let engine = AVAudioEngine(), input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let onBuffer else {
            throw AudioCaptureError(message: "没有可用的麦克风")
        }
        deviceID = Self.defaultInput()
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in onBuffer(buffer) }
        self.engine = engine
        engine.prepare()
        do { try engine.start() } catch {
            teardown()
            throw AudioCaptureError(message: "启动麦克风失败：\(error.localizedDescription)")
        }
    }

    private func teardown() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    /// 系统当前的默认麦克风
    private static func defaultInput() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return id
    }
}
