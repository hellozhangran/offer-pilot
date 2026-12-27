import Foundation

enum AgentError: LocalizedError {
    case notFound
    case connectionLost
    /// 要接着聊的那个会话在命令行里找不到了，例如记录被清理过
    case sessionLost
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "没有找到可用的 Codex 或 Claude Code。请先安装其中一个，在终端里登录或配好中转，再点重试。"
        case .connectionLost:
            return "之前选的 AI 现在找不到了。请在输入框左下角重新选一个。"
        case .sessionLost: return "之前的会话记录找不到了，请重试。"
        case .failed(let message): return message
        }
    }
}

/// 跑一轮对话：启动命令行、喂入提示词、边读边回调文字
enum AgentRunner {
    /// 正在跑的命令行；退出 App 时要一起停掉
    private static let lock = NSLock()
    private static var running: Set<pid_t> = []

    /// 退出 App 时调用：没有界面看着，不能让它在后台继续执行命令
    static func terminateAll() { lock.withLock { running }.forEach(ProcessTree.terminate) }

    /// 返回完整原文（含操作块）；取消任务会结束命令行和它正在执行的命令。不限时长，由用户自己决定要不要停
    /// - model: 为 nil 时用终端里的默认模型
    /// - session: 接着哪个会话继续；为 nil 时新开
    /// - onSession: 一拿到会话编号就回调，中途停止也能接着聊
    static func run(
        _ connection: AgentConnection, model: String?, session: String? = nil, prompt: String,
        onSession: @escaping @Sendable (String) -> Void = { _ in }, onText: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let engine = connection.engine
        var arguments = connection.arguments
        // 默认模型在 Claude Code 那边由它自己决定；Codex 的别名可能带了 -m，统一在这里给
        let chosen = model ?? (engine == .codex ? connection.defaultModel.id : "")
        switch engine {
        case .codex: arguments += (chosen.isEmpty ? [] : ["-m", chosen]) + (session.map { ["resume", $0] } ?? []) + ["-"]
        case .claude: arguments += (chosen.isEmpty ? [] : ["--model", chosen]) + (session.map { ["--resume", $0] } ?? [])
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
        let parser = AgentOutputParser(engine: engine, onSession: onSession, onText: onText)

        return try await withTaskCancellationHandler {
            do { try process.run() } catch { throw AgentError.failed("启动 \(engine.title) 失败：\(error.localizedDescription)") }
            let pid = process.processIdentifier
            lock.withLock { _ = running.insert(pid) }
            process.terminationHandler = { _ in lock.withLock { _ = running.remove(pid) } }
            // 刚启动就退出的，上面那句可能来不及触发
            if !process.isRunning { lock.withLock { _ = running.remove(pid) } }

            // 三个管道要同时读写，否则内容一多就会互相堵死
            // Codex 没有单独的系统提示词参数，拼在最前面
            let data = Data((engine == .codex ? AgentProtocol.instructions + "\n\n" + prompt : prompt).utf8)
            input.fileHandleForWriting.ignoreBrokenPipe()
            DispatchQueue.global().async {
                try? input.fileHandleForWriting.write(contentsOf: data)
                try? input.fileHandleForWriting.close()
            }
            async let errorText = lines(of: errors.fileHandleForReading, from: process).reduce(into: "") { $0 += $1 + "\n" }
            for await line in lines(of: output.fileHandleForReading, from: process, until: { parser.isSettled }) {
                parser.consume(line)
                if parser.isSettled { break }
            }
            try Task.checkCancellation()
            // 答完就给结果，不等它退出：Codex 关闭 MCP 要好几秒，偶尔还会卡住。留它在后台收尾，太久就强制结束
            if parser.isSettled {
                DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                    if process.isRunning { ProcessTree.terminate(pid) }
                }
                return try parser.finish(exitCode: 0, stderr: "")
            }
            let stderr = await errorText
            process.waitUntilExit()
            try Task.checkCancellation()
            return try parser.finish(exitCode: process.terminationStatus, stderr: stderr)
        } onCancel: {
            if process.isRunning { ProcessTree.terminate(process.processIdentifier) }
        }
    }

    /// 逐行读输出。不用系统的 bytes.lines：它全局共用一条通道，两个对话同时回复时会互相堵住
    /// 命令行退出后就不再等：它启动的后台程序可能一直占着管道，等下去永远没有结尾
    private static func lines(
        of handle: FileHandle, from process: Process, until isSettled: @escaping @Sendable () -> Bool = { false }
    ) -> AsyncStream<String> {
        AsyncStream { continuation in
            DispatchQueue(label: "offerpilot.agent.output").async {
                var buffer = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
                while true {
                    // 先看进程再看管道，保证退出前写的内容都读得到
                    let isRunning = process.isRunning
                    var state = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&state, 1, 300)
                    if ready > 0 {
                        let count = read(handle.fileDescriptor, &chunk, chunk.count)
                        guard count > 0 else { break }
                        buffer.append(contentsOf: chunk[..<count])
                        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                            continuation.yield(String(decoding: buffer[..<newline], as: UTF8.self))
                            buffer = Data(buffer[buffer.index(after: newline)...])
                        }
                    } else if !isRunning || isSettled() { break }
                }
                if !buffer.isEmpty { continuation.yield(String(decoding: buffer, as: UTF8.self)) }
                continuation.finish()
            }
        }
    }

    /// 固定在 App 自己的目录里运行：会话记录按目录存，换了目录就接不上；读写别处的文件不受影响
    private static func workingDirectory() throws -> URL {
        let folder = URL.applicationSupportDirectory.appendingPathComponent("OfferPilot/Agent", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// 逐行解析两家的 JSON 事件流
final class AgentOutputParser {
    private let engine: AgentEngine
    private let onSession: @Sendable (String) -> Void
    private let onText: @Sendable (String) -> Void
    private var text = ""
    /// 新的一段话开始了，下一个字到来时替换掉上一段
    private var startsOver = false
    private var failure: String?
    private var completed = false
    private let lock = NSLock()
    /// 答完的时间；之后又有新内容就重新算
    private var completedAt: Date?

    /// 是否可以不等命令行退出就收工。Codex 说完成就是完成；Claude Code 可能还在等后台任务，安静 30 秒才算
    var isSettled: Bool {
        guard let time = lock.withLock({ completedAt }) else { return false }
        return engine == .codex || Date().timeIntervalSince(time) > 30
    }

    init(engine: AgentEngine, onSession: @escaping @Sendable (String) -> Void = { _ in }, onText: @escaping @Sendable (String) -> Void) {
        self.engine = engine
        self.onSession = onSession
        self.onText = onText
    }

    func consume(_ line: String) {
        guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch engine {
        case .codex: consumeCodex(type, event)
        case .claude: consumeClaude(type, event)
        }
        lock.withLock { completedAt = completed ? .now : nil }
    }

    /// Codex：整条消息一次给出；可能先有过程说明再有最终答复，以最后一条为准
    private func consumeCodex(_ type: String, _ event: [String: Any]) {
        switch type {
        case "thread.started":
            if let id = event["thread_id"] as? String { onSession(id) }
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
        // 子任务自己说的话不是给用户的回复
        if event["parent_tool_use_id"] is String { return }
        switch type {
        case "system":
            if event["subtype"] as? String == "init", let id = event["session_id"] as? String { onSession(id) }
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
        if completed, exitCode == 0, !text.isEmpty { return text }
        // 两家找不到会话时的原话；要在归纳原因之前认出来，由调用方改成新开一个会话
        if [failure ?? "", stderr].contains(where: { $0.contains("No conversation found") || $0.contains("no rollout found") }) {
            throw AgentError.sessionLost
        }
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
