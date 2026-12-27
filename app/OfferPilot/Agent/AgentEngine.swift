import Foundation

enum AgentError: LocalizedError {
    case notFound
    case connectionLost
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "没有找到可用的 Codex 或 Claude Code。请先安装其中一个，在终端里登录或配好中转，再点重试。"
        case .connectionLost:
            return "之前选的 AI 现在找不到了。请在输入框左下角重新选一个。"
        case .failed(let message): return message
        }
    }
}

/// 跑一轮对话：启动命令行、喂入提示词、边读边回调文字
enum AgentRunner {
    /// 超过这么久没跑完就当作失败
    private static let timeout: TimeInterval = 240

    /// 返回完整原文（含操作块）；取消任务会结束子进程
    /// model 为 nil 时用终端里的默认模型
    static func run(_ connection: AgentConnection, model: String?, prompt: String, onText: @escaping @Sendable (String) -> Void) async throws -> String {
        let engine = connection.engine
        var arguments = connection.arguments
        // 默认模型在 Claude Code 那边由设置和环境变量带过去；Codex 忽略了用户配置，要自己补
        let chosen = model ?? (engine == .codex ? connection.defaultModel.id : "")
        switch engine {
        case .codex: arguments += (chosen.isEmpty ? [] : ["-c", "model=\(TOMLValue.quoted(chosen))"]) + ["-"]
        case .claude: arguments += chosen.isEmpty ? [] : ["--model", chosen]
        }
        var settingsFile: URL?
        defer { settingsFile.map { try? FileManager.default.removeItem(at: $0) } }
        if !connection.settings.isEmpty {
            let file = try writeSettings(connection.settings)
            settingsFile = file
            arguments += ["--settings", file.path]
        }
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: connection.executable)
        process.arguments = arguments
        process.environment = connection.environment
        process.currentDirectoryURL = try workingDirectory()
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let parser = AgentOutputParser(engine: engine, onText: onText)

        return try await withTaskCancellationHandler {
            do { try process.run() } catch { throw AgentError.failed("启动 \(engine.title) 失败：\(error.localizedDescription)") }
            let timer = Task {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                parser.markTimedOut()
                process.terminate()
            }
            defer { timer.cancel() }

            // 三个管道要同时读写，否则内容一多就会互相堵死
            // Codex 没有单独的系统提示词参数，拼在最前面
            let data = Data((engine == .codex ? AgentProtocol.instructions + "\n\n" + prompt : prompt).utf8)
            input.fileHandleForWriting.ignoreBrokenPipe()
            DispatchQueue.global().async {
                try? input.fileHandleForWriting.write(contentsOf: data)
                try? input.fileHandleForWriting.close()
            }
            async let errorText = Task.detached {
                String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            }.value
            for await line in lines(of: output.fileHandleForReading) { parser.consume(line) }
            let stderr = await errorText
            process.waitUntilExit()
            try Task.checkCancellation()
            return try parser.finish(exitCode: process.terminationStatus, stderr: stderr)
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    /// 逐行读输出。不用系统的 bytes.lines：它全局共用一条通道，两个对话同时回复时会互相堵住
    private static func lines(of handle: FileHandle) -> AsyncStream<String> {
        AsyncStream { continuation in
            DispatchQueue(label: "offerpilot.agent.output").async {
                var buffer = Data()
                while case let chunk = handle.availableData, !chunk.isEmpty {
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                        continuation.yield(String(decoding: buffer[..<newline], as: UTF8.self))
                        buffer = Data(buffer[buffer.index(after: newline)...])
                    }
                }
                if !buffer.isEmpty { continuation.yield(String(decoding: buffer, as: UTF8.self)) }
                continuation.finish()
            }
        }
    }

    /// 设置里可能有取密钥的命令，写进仅本人可读的临时文件，用完即删
    private static func writeSettings(_ settings: [String: Any]) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("offerpilot-\(UUID().uuidString).json")
        let data = try JSONSerialization.data(withJSONObject: settings)
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw AgentError.failed("临时文件写入失败，请检查磁盘空间。")
        }
        return file
    }

    /// 在一个空目录里运行，免得读到别的项目说明
    private static func workingDirectory() throws -> URL {
        let folder = URL.applicationSupportDirectory.appendingPathComponent("OfferPilot/Agent", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// 逐行解析两家的 JSON 事件流
final class AgentOutputParser {
    private let engine: AgentEngine
    private let onText: @Sendable (String) -> Void
    private var text = ""
    /// 新的一段话开始了，下一个字到来时替换掉上一段
    private var startsOver = false
    private var failure: String?
    private var completed = false
    private let lock = NSLock()
    private var timedOut = false

    init(engine: AgentEngine, onText: @escaping @Sendable (String) -> Void) {
        self.engine = engine
        self.onText = onText
    }

    /// 超时由另一个线程标记，需要加锁
    func markTimedOut() { lock.withLock { timedOut = true } }

    func consume(_ line: String) {
        guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch engine {
        case .codex: consumeCodex(type, event)
        case .claude: consumeClaude(type, event)
        }
    }

    /// Codex：整条消息一次给出；可能先有过程说明再有最终答复，以最后一条为准
    private func consumeCodex(_ type: String, _ event: [String: Any]) {
        switch type {
        case "item.completed":
            guard let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message",
                  let message = item["text"] as? String else { return }
            text = message
            onText(text)
        case "turn.completed":
            completed = true
        case "turn.failed":
            failure = (event["error"] as? [String: Any])?["message"] as? String ?? "Codex 没有完成回复"
        case "error":
            // 断线重连也会发 error，先记着，最后没成功才用
            failure = event["message"] as? String ?? failure
        default: break
        }
    }

    /// Claude Code：逐字增量 + 结尾的 result 事件
    /// 联网时会先说一句「我查一下」，查完再另起一段正式回答；前一句留到正式回答开始时才换掉
    private func consumeClaude(_ type: String, _ event: [String: Any]) {
        switch type {
        case "stream_event":
            guard let inner = event["event"] as? [String: Any] else { return }
            if inner["type"] as? String == "message_start" { startsOver = true }
            guard inner["type"] as? String == "content_block_delta",
                  let delta = inner["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let piece = delta["text"] as? String else { return }
            text = startsOver ? piece : text + piece
            startsOver = false
            onText(text)
        case "result":
            let result = event["result"] as? String
            if event["is_error"] as? Bool == true || event["subtype"] as? String != "success" {
                failure = result ?? "Claude Code 没有完成回复"
            } else {
                completed = true
                if let result, !result.isEmpty { text = result }
            }
        default: break
        }
    }

    /// 进程结束后给出结果；没有正常完成就抛出最有用的原因
    func finish(exitCode: Int32, stderr: String) throws -> String {
        if lock.withLock({ timedOut }) { throw AgentError.failed("\(engine.title) 太久没有回复。") }
        if completed, exitCode == 0, !text.isEmpty { return text }
        let detail = failure ?? stderr.split(separator: "\n").last.map(String.init) ?? "退出码 \(exitCode)"
        throw AgentError.failed(Self.explain(detail, engine: engine))
    }

    /// 常见原因翻成用户能照着做的话，原文附在后面方便排查
    static func explain(_ detail: String, engine: AgentEngine) -> String {
        let text = detail.lowercased()
        func has(_ words: String...) -> Bool { words.contains(where: text.contains) }
        let hint: String
        if has("on hold", "account_on_hold", "suspended", "disabled") {
            hint = "\(engine.title) 登录的账号被停用了。"
        } else if has("not logged in", "/login", "401", "unauthorized", "invalid api key", "authentication", "expired") {
            hint = "\(engine.title) 的登录或密钥失效了，请在终端里重新登录或更新密钥。"
        } else if has("missing environment variable") {
            hint = "\(engine.title) 的配置里引用了一个没有设置的环境变量。"
        } else if has("429", "rate limit", "usage limit", "quota", "credit balance", "insufficient") {
            hint = "\(engine.title) 的额度用完了或请求太频繁。"
        } else if has("econnrefused", "enotfound", "etimedout", "connection", "network", "timed out", "stream disconnected") {
            hint = "\(engine.title) 连不上服务，请检查网络和代理软件是否开着。"
        } else if has("model") {
            hint = "\(engine.title) 当前配置的模型用不了。"
        } else {
            hint = "\(engine.title) 没有正常回复。"
        }
        return "\(hint)（\(detail.prefix(240))）"
    }
}
