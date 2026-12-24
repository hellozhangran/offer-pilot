import AVFoundation
import Foundation

/// Deepgram 云端流式识别：WebSocket 推 16kHz 单声道 16bit PCM，收实时结果
/// 断句规则：is_final 的片段累加成一句，speech_final 或 UtteranceEnd 时整句定稿
final class DeepgramRecognizer: SpeechRecognizer, @unchecked Sendable {
    let displayName = "Deepgram"
    let inputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private let apiKey: String
    private let queue = DispatchQueue(label: "offerpilot.deepgram")
    // socket 会被音频线程读取，用锁保护
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var keepAlive: DispatchSourceTimer?
    private var callbacks: RecognizerCallbacks?
    // 当前这句已经定下来的片段（只在 queue 上读写）
    private var committed = ""
    private var stopped = false

    init(apiKey: String) {
        self.apiKey = apiKey
    }

    /// 建立 WebSocket 连接并开始收结果；Key 错误会在第一次收消息时报出来
    func start(callbacks: RecognizerCallbacks) async throws {
        var components = URLComponents(string: "wss://api.deepgram.com/v1/listen")!
        components.queryItems = [
            URLQueryItem(name: "model", value: "nova-3"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "interim_results", value: "true"),
            URLQueryItem(name: "smart_format", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
            // 静音 500ms 判定一句说完；UtteranceEnd 兜底（需要 interim_results）
            URLQueryItem(name: "endpointing", value: "500"),
            URLQueryItem(name: "utterance_end_ms", value: "1200"),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")

        let socket = URLSession.shared.webSocketTask(with: request)
        queue.sync {
            self.callbacks = callbacks
            self.stopped = false
        }
        lock.withLock { self.socket = socket }
        socket.resume()
        receive(on: socket)

        // 没声音时 Deepgram 10 秒会断开，每 5 秒发一次 KeepAlive
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak socket] in
            socket?.send(.string(#"{"type":"KeepAlive"}"#)) { _ in }
        }
        timer.resume()
        keepAlive = timer
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.int16ChannelData, buffer.frameLength > 0 else { return }
        let data = Data(bytes: channel[0], count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
        lock.lock()
        let current = socket
        lock.unlock()
        current?.send(.data(data)) { _ in }
    }

    func stop() {
        keepAlive?.cancel()
        keepAlive = nil
        lock.lock()
        let current = socket
        socket = nil
        lock.unlock()
        queue.sync {
            stopped = true
            callbacks = nil
            committed = ""
        }
        // 先告诉 Deepgram 收尾，再关连接
        current?.send(.string(#"{"type":"CloseStream"}"#)) { _ in
            current?.cancel(with: .normalClosure, reason: nil)
        }
    }

    /// 循环收消息，每条交给 queue 处理
    private func receive(on socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message {
                    self.queue.async { self.handle(text) }
                }
                self.receive(on: socket)
            case .failure(let error):
                self.queue.async {
                    guard !self.stopped else { return }
                    self.callbacks?.onError("Deepgram 连接断开：\(error.localizedDescription)（检查 Key 是否正确）")
                }
            }
        }
    }

    /// 解析一条 Deepgram 消息
    private func handle(_ text: String) {
        guard let callbacks,
              let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String
        else { return }

        if type == "UtteranceEnd" {
            emitFinal()
            return
        }
        guard type == "Results",
              let channel = json["channel"] as? [String: Any],
              let alternatives = channel["alternatives"] as? [[String: Any]],
              let transcript = (alternatives.first?["transcript"] as? String)?.trimmed
        else { return }

        let isFinal = json["is_final"] as? Bool ?? false
        let speechFinal = json["speech_final"] as? Bool ?? false

        if isFinal {
            // 这一片段定了，累加进当前句
            if !transcript.isEmpty {
                committed = committed.isEmpty ? transcript : committed + " " + transcript
            }
            if speechFinal {
                emitFinal()
            } else if !committed.isEmpty {
                callbacks.onPartial(committed)
            }
        } else if !transcript.isEmpty {
            // 未定稿片段：已定部分 + 正在说的部分
            callbacks.onPartial(committed.isEmpty ? transcript : committed + " " + transcript)
        }
    }

    /// 把累积的一整句发出去
    private func emitFinal() {
        guard !committed.isEmpty else { return }
        callbacks?.onFinal(committed)
        committed = ""
    }
}
