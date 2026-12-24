import AVFoundation

/// 麦克风采集：用 AVAudioEngine 在输入节点上挂 tap，原格式写入文件
final class MicRecorder {
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?

    /// 开始采集：录音写到 base（自动加扩展名），每个缓冲块回调一次音量
    func start(recordingTo base: URL, onLevel: @escaping @Sendable (Float) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioCaptureError(message: "没有可用的麦克风")
        }
        let file = try makeRecordingFile(base: base, format: format)
        self.file = file

        // file 弱引用：停止时释放文件即触发写完收尾
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak file] buffer, _ in
            try? file?.write(from: buffer)
            onLevel(displayLevel(of: buffer))
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw AudioCaptureError(message: "启动麦克风失败：\(error.localizedDescription)")
        }
    }

    /// 停止采集并关闭文件
    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        file = nil
    }
}
