import AVFoundation
import Foundation

/// Deepgram 云端流式识别：WebSocket 推 16kHz 单声道 16bit PCM，收实时结果
/// 断句规则：is_final 的片段累加成一句，speech_final 或 UtteranceEnd 时整句定稿
/// 面试动辄一小时，断线会自动重连，并补发断线期间和还没出结果的声音
final class DeepgramRecognizer: SpeechRecognizer, @unchecked Sendable {
    let displayName = "Deepgram"
    let inputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    /// 一块待发或已发的声音
    private struct Chunk {
        let data: Data
        let time: TimeInterval
        var duration: TimeInterval { Double(data.count) / 32_000 }
    }

    private let apiKey: String
    // 以下状态只在 queue 上读写
    private let queue = DispatchQueue(label: "offerpilot.deepgram")
    private var callbacks: RecognizerCallbacks?
    private var socket: URLSessionWebSocketTask?
    private var isConnected = false
    private var isStopping = false
    private var retries = 0
    private var keepAlive: DispatchSourceTimer?
    /// 等第一次连接的结果
    private var startWaiter: CheckedContinuation<Void, Error>?
    /// 停止时等服务器把最后一句吐完
    private var stopWaiter: CheckedContinuation<Void, Never>?

    /// 连上之前攒着的声音
    private var pending: [Chunk] = []
    /// 已发出、还没出定稿结果的声音，断线后重发
    private var unconfirmed: [Chunk] = []
    /// Deepgram 的时间从每次连接算起；记下对应关系，换算成整场面试里的时间
    private var anchors: [(stream: TimeInterval, session: TimeInterval)] = []
    private var sentSeconds: TimeInterval = 0

    /// 当前这句已经定下来的词，以及还没定下来的尾巴
    private var committed = ""
    private var words: [RecognizedWord] = []
    private var tail = ""

    /// 断线时最多攒这么久的声音
    private static let maxPending: TimeInterval = 180

    init(apiKey: String) {
        self.apiKey = apiKey
    }

    /// 建立连接。Key 不对直接报错；只是网络不通时照常开始，边录边重连
    func start(callbacks: RecognizerCallbacks) async throws {
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            queue.async {
                self.callbacks = callbacks
                self.startWaiter = waiter
                self.connect()
                // 连得太慢也先开始，不耽误面试
                self.queue.asyncAfter(deadline: .now() + 6) {
                    guard self.startWaiter != nil else { return }
                    callbacks.onConnection(false)
                    self.finishStart()
                }
                // 长时间没有声音数据时 Deepgram 10 秒会断开，每 5 秒发一次 KeepAlive
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now() + 5, repeating: 5)
                timer.setEventHandler { [weak self] in
                    guard let self, self.isConnected else { return }
                    self.socket?.send(.string(#"{"type":"KeepAlive"}"#)) { _ in }
                }
                timer.resume()
                self.keepAlive = timer
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        guard let channel = buffer.int16ChannelData, buffer.frameLength > 0 else { return }
        let chunk = Chunk(data: Data(bytes: channel[0], count: Int(buffer.frameLength) * MemoryLayout<Int16>.size), time: time)
        queue.async {
            guard !self.isStopping else { return }
            if self.isConnected {
                self.send(chunk)
            } else {
                self.pending.append(chunk)
                while let first = self.pending.first, chunk.time - first.time > Self.maxPending { self.pending.removeFirst() }
            }
        }
    }

    /// 告诉 Deepgram 收尾，等它把最后的结果发完（最多 3 秒），没定稿的内容也一并交出去
    func stop() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            queue.async {
                self.isStopping = true
                self.keepAlive?.cancel()
                self.keepAlive = nil
                self.finishStart()
                self.stopWaiter = waiter
                guard self.isConnected else { return self.finishStop() }
                self.socket?.send(.string(#"{"type":"CloseStream"}"#)) { _ in }
                self.queue.asyncAfter(deadline: .now() + 3) { self.finishStop() }
            }
        }
    }

    private func finishStart(_ error: Error? = nil) {
        guard let waiter = startWaiter else { return }
        startWaiter = nil
        if let error { waiter.resume(throwing: error) } else { waiter.resume() }
    }

    private func finishStop() {
        guard let waiter = stopWaiter else { return }
        stopWaiter = nil
        if !tail.isEmpty {
            committed = committed.isEmpty ? tail : committed + " " + tail
            tail = ""
        }
        emitFinal()
        callbacks = nil
        isConnected = false
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        waiter.resume()
    }

    // MARK: - 连接

    private func connect() {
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
        self.socket = socket
        socket.resume()
        receive(on: socket)
        // ping 有回应才算真正连上
        socket.sendPing { [weak self, weak socket] error in
            self?.queue.async {
                guard let self, let socket, socket === self.socket, error == nil else { return }
                self.didConnect()
            }
        }
    }

    /// 连上了：先补发没出结果的和断线期间攒下的声音
    private func didConnect() {
        isConnected = true
        retries = 0
        anchors = []
        sentSeconds = 0
        let backlog = unconfirmed + pending
        unconfirmed = []
        pending = []
        backlog.forEach(send)
        callbacks?.onConnection(true)
        finishStart()
    }

    private func didDisconnect(_ socket: URLSessionWebSocketTask, error: Error) {
        guard socket === self.socket else { return }
        self.socket = nil
        isConnected = false
        if isStopping { return finishStop() }
        // 没定稿的尾巴会随补发的声音重新识别，留着会重复
        tail = ""
        // 401/403 是 Key 不对，402 是余额不足，重试没有意义
        if let status = (socket.response as? HTTPURLResponse)?.statusCode, [401, 402, 403].contains(status) {
            let message = status == 402 ? "Deepgram 余额不足，请充值后再试" : "Deepgram Key 无效，请到设置里检查"
            callbacks?.onConnection(false)
            if startWaiter != nil {
                keepAlive?.cancel()
                keepAlive = nil
                finishStart(AudioCaptureError(message: message))
            } else {
                callbacks?.onError(message)
            }
            return
        }
        callbacks?.onConnection(false)
        finishStart()
        // 隔 1、2、4、8 秒重试，之后固定 8 秒
        let delay = pow(2, Double(min(retries, 3)))
        retries += 1
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.socket == nil, !self.isStopping else { return }
            self.connect()
        }
    }

    private func send(_ chunk: Chunk) {
        // 声音中间有断档时补记一次对应关系
        let expected = anchors.last.map { $0.session + sentSeconds - $0.stream }
        if expected == nil || abs(expected! - chunk.time) > 0.2 { anchors.append((sentSeconds, chunk.time)) }
        sentSeconds += chunk.duration
        unconfirmed.append(chunk)
        socket?.send(.data(chunk.data)) { _ in }
    }

    /// Deepgram 的时间 → 整场面试里的时间
    private func sessionTime(_ stream: TimeInterval) -> TimeInterval {
        guard let anchor = anchors.last(where: { $0.stream <= stream + 0.001 }) ?? anchors.first else { return stream }
        return anchor.session + stream - anchor.stream
    }

    // MARK: - 结果

    /// 循环收消息，每条交给 queue 处理
    private func receive(on socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message {
                    self.queue.async { if socket === self.socket { self.handle(text) } }
                }
                self.receive(on: socket)
            case .failure(let error):
                self.queue.async { self.didDisconnect(socket, error: error) }
            }
        }
    }

    private struct Message: Decodable {
        struct Channel: Decodable { let alternatives: [Alternative] }
        struct Alternative: Decodable {
            let transcript: String
            let words: [Word]?
        }
        struct Word: Decodable {
            let word: String
            let punctuated_word: String?
            let start, end, confidence: Double
        }
        struct Header: Decodable { let type: String }
        let start, duration: Double
        let is_final, speech_final: Bool?
        let channel: Channel
    }

    /// 解析一条 Deepgram 消息
    private func handle(_ text: String) {
        let data = Data(text.utf8), decoder = JSONDecoder()
        guard let type = try? decoder.decode(Message.Header.self, from: data).type else { return }
        if type == "UtteranceEnd" { return emitFinal() }
        guard type == "Results", let message = try? decoder.decode(Message.self, from: data),
              let best = message.channel.alternatives.first else { return }
        let transcript = best.transcript.trimmed

        guard message.is_final == true else {
            // 未定稿片段：已定部分 + 正在说的部分
            tail = transcript
            if !transcript.isEmpty { callbacks?.onPartial(committed.isEmpty ? transcript : committed + " " + transcript) }
            return
        }
        // 这一段定了：它之前的声音不用再留着重发
        tail = ""
        let confirmed = sessionTime(message.start + message.duration)
        unconfirmed.removeAll { $0.time + $0.duration <= confirmed + 0.01 }
        if !transcript.isEmpty {
            committed = committed.isEmpty ? transcript : committed + " " + transcript
            words += (best.words ?? []).map {
                RecognizedWord(
                    text: $0.punctuated_word ?? $0.word, start: sessionTime($0.start), end: sessionTime($0.end), confidence: $0.confidence
                )
            }
        }
        if message.speech_final == true {
            emitFinal()
        } else if !committed.isEmpty {
            callbacks?.onPartial(committed)
        }
    }

    /// 把累积的一整句发出去
    private func emitFinal() {
        guard !committed.isEmpty else { return }
        let now = sessionTime(sentSeconds)
        callbacks?.onFinal(RecognizedLine(text: committed, start: words.first?.start ?? now, end: words.last?.end ?? now, words: words))
        committed = ""
        words = []
    }
}
