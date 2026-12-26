import Foundation

/// 本机 AI 命令行；复用用户已经登录好的账号，App 不碰任何凭证
enum AgentEngine: String, CaseIterable, Identifiable {
    case codex, claude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        }
    }

    /// 启动参数。两家都关掉工具、不读用户自己的配置、不留会话记录：
    /// 这里只需要它读文字、写文字，不能让聊天内容或网页触发本机操作
    fileprivate var arguments: [String] {
        switch self {
        case .codex:
            let disabled = [
                "shell_tool", "unified_exec", "apps", "plugins", "multi_agent", "image_generation", "browser_use", "computer_use",
            ]
            return ["exec", "--json", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules",
                    "-s", "read-only", "--web-search", "disabled", "--effort", "low", "-c", "approval_policy=\"never\""]
                + disabled.flatMap { ["--disable", $0] } + ["-"]
        case .claude:
            return ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--tools", "",
                    "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
                    "--system-prompt", AgentProtocol.instructions]
        }
    }

    /// 从标准输入送进去的内容；Codex 没有单独的系统提示词参数，拼在最前面
    fileprivate func input(_ prompt: String) -> String {
        self == .codex ? AgentProtocol.instructions + "\n\n" + prompt : prompt
    }
}

enum AgentError: LocalizedError {
    case notInstalled(AgentEngine)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled: return "没有找到 Codex 或 Claude Code，请先安装并登录其中一个。"
        case .failed(let message): return message
        }
    }
}

/// 找到命令行程序。从访达启动的 App 拿不到终端里的 PATH，所以先查常见安装位置，再问登录 shell
enum AgentLocator {
    static func find(_ engine: AgentEngine) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var folders = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local",
                       "\(home)/.volta/bin", "\(home)/.bun/bin", "\(home)/.npm-global/bin"]
        // nvm 每个 node 版本一个目录，新版本优先
        let nvm = "\(home)/.nvm/versions/node"
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []
        folders += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
        for folder in folders {
            let path = "\(folder)/\(engine.rawValue)"
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return askShell(engine)
    }

    /// 用登录 shell 查路径；最多等 5 秒，避免用户的 shell 配置卡住 App
    private static func askShell(_ engine: AgentEngine) -> URL? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lic", "whence -p \(engine.rawValue)"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let path = String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init)?.trimmed ?? ""
        return path.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }
}

/// 跑一轮对话：启动命令行、喂入提示词、边读边回调文字
enum AgentRunner {
    /// 超过这么久没跑完就当作失败
    private static let timeout: TimeInterval = 240

    /// 返回完整原文（含操作块）；取消任务会结束子进程
    static func run(_ engine: AgentEngine, prompt: String, onText: @escaping @Sendable (String) -> Void) async throws -> String {
        // 找程序可能要问 shell，放到后台做
        guard let executable = await Task.detached(operation: { AgentLocator.find(engine) }).value else {
            throw AgentError.notInstalled(engine)
        }
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = executable
        process.arguments = engine.arguments
        process.environment = environment(for: executable)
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
            let data = Data(engine.input(prompt).utf8)
            DispatchQueue.global().async {
                try? input.fileHandleForWriting.write(contentsOf: data)
                try? input.fileHandleForWriting.close()
            }
            async let errorText = Task.detached {
                String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            }.value
            for try await line in output.fileHandleForReading.bytes.lines { parser.consume(line) }
            let stderr = await errorText
            process.waitUntilExit()
            try Task.checkCancellation()
            return try parser.finish(exitCode: process.terminationStatus, stderr: stderr)
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    /// 干净的环境变量：不把 App 启动环境里的密钥、代理会话等带进去；PATH 带上程序所在目录（npm 装的要在那里找 node）
    private static func environment(for executable: URL) -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var result = ["PATH": "\(executable.deletingLastPathComponent().path):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"] {
            result[key] = current[key]
        }
        return result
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
    private func consumeClaude(_ type: String, _ event: [String: Any]) {
        switch type {
        case "stream_event":
            guard let inner = event["event"] as? [String: Any], inner["type"] as? String == "content_block_delta",
                  let delta = inner["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let piece = delta["text"] as? String else { return }
            text += piece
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
        throw AgentError.failed("\(engine.title)：\(detail.prefix(300))")
    }
}
