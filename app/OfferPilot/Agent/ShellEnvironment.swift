import Foundation

/// 跑一个短命令并拿到标准输出；到时间就杀掉，绝不把 App 卡住
enum CommandProbe {
    struct Output {
        /// 超时被杀时为 nil
        let status: Int32?
        let data: Data
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    /// - until: 输出满足条件就提前结束。有些人的 shell 配置会留下后台进程占着管道，等不到正常结束
    static func run(
        _ executable: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval,
        until isComplete: (@Sendable (Data) -> Bool)? = nil
    ) -> Output? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        let lock = NSLock()
        var buffer = Data()
        let done = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            let finished: Bool = lock.withLock {
                buffer.append(chunk)
                return chunk.isEmpty || isComplete?(buffer) == true
            }
            if finished {
                handle.readabilityHandler = nil
                done.signal()
            }
        }
        guard (try? process.run()) != nil else {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
        pipe.fileHandleForReading.readabilityHandler = nil
        // 输出收齐后给一点时间正常退出，不退就强制结束
        let deadline = Date().addingTimeInterval(timedOut ? 0 : 0.5)
        while process.isRunning, Date() < deadline { usleep(10_000) }
        let exited = !process.isRunning
        if !exited { kill(process.processIdentifier, SIGKILL) }
        return Output(status: exited ? process.terminationStatus : nil, data: lock.withLock { buffer })
    }
}

/// 还原用户在终端里的环境变量
/// 从访达启动的 App 拿不到 ~/.zshrc 里 export 的 PATH、中转地址、密钥和网络代理，所以跑一次用户的 shell 取出来（VS Code 也是这么做的）
enum ShellEnvironment {
    private static let mark = "__OFFERPILOT_ENV__"

    static func resolve() -> [String: String] {
        let base = baseEnvironment()
        // 用 /bin/sh 包一层，bash / zsh / fish / tcsh 都能照原样执行；-0 用空字符分隔，变量值里有换行也不会错
        let command = "/bin/sh -c 'echo \(mark); /usr/bin/env -0; echo \(mark)'"
        for (shell, arguments, timeout) in attempts(shell: base["SHELL"] ?? "/bin/zsh") {
            let output = CommandProbe.run(shell, arguments + [command], environment: base, timeout: timeout) { data in
                data.ranges(of: Data(mark.utf8)).count >= 2
            }
            if let output, let environment = parse(output.data) { return cleaned(environment) }
        }
        return base
    }

    /// 先试交互式登录 shell：多数人把 export 写在 .zshrc / .bashrc，只有交互式才会读；卡住或失败再退一步
    private static func attempts(shell: String) -> [(String, [String], TimeInterval)] {
        let name = (shell as NSString).lastPathComponent
        var result: [(String, [String], TimeInterval)] = ["csh", "tcsh"].contains(name)
            ? [(shell, ["-ic"], 12), (shell, ["-c"], 5)]
            : [(shell, ["-i", "-l", "-c"], 12), (shell, ["-l", "-c"], 5)]
        if name != "zsh" { result.append(("/bin/zsh", ["-l", "-c"], 5)) }
        return result
    }

    /// 两个标记之间才是环境变量，之前可能有用户 shell 配置打印的欢迎语
    static func parse(_ data: Data) -> [String: String]? {
        let marks = data.ranges(of: Data(mark.utf8))
        guard marks.count >= 2 else { return nil }
        var result: [String: String] = [:]
        for entry in data[marks[0].upperBound..<marks[1].lowerBound].split(separator: 0) {
            let text = String(decoding: entry, as: UTF8.self).drop { $0 == "\n" }
            guard let equal = text.firstIndex(of: "=") else { continue }
            result[String(text[..<equal])] = String(text[text.index(after: equal)...])
        }
        return result["PATH"] == nil ? nil : result
    }

    /// 启动 shell 用的初始环境；SHELL 以系统账户里登记的为准
    private static func baseEnvironment() -> [String: String] {
        var result = cleaned(ProcessInfo.processInfo.environment)
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            result["SHELL"] = String(cString: shell)
        }
        result["HOME"] = result["HOME"] ?? NSHomeDirectory()
        result["USER"] = result["USER"] ?? NSUserName()
        result["PATH"] = result["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        result["TERM"] = "dumb"
        return result
    }

    /// 去掉「正处在某个 AI 会话里」的标记，否则命令行会以为自己是嵌套启动的
    /// 只影响 OfferPilot 恰好被 Claude Code / Codex / Paseo 拉起的情况
    private static func cleaned(_ environment: [String: String]) -> [String: String] {
        let exact: Set = ["CLAUDECODE", "CLAUDE_AGENT_SDK_VERSION", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT",
                          "CLAUDE_CODE_EXECPATH", "CLAUDE_EFFORT", "CLAUDE_PID", "_", "PWD", "OLDPWD", "SHLVL"]
        let prefixes = ["CLAUDE_CODE_SESSION", "CLAUDE_CODE_CHILD", "CLAUDE_CODE_MESSAGING", "PASEO_"]
        let codexUserKeys: Set = ["CODEX_HOME", "CODEX_API_KEY", "CODEX_CA_CERTIFICATE"]
        return environment.filter { key, _ in
            if exact.contains(key) || prefixes.contains(where: key.hasPrefix) { return false }
            return !key.hasPrefix("CODEX_") || codexUserKeys.contains(key)
        }
    }
}
