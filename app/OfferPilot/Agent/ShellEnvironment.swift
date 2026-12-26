import Foundation

/// 跑一个短命令并拿到标准输出；到时间就杀掉，绝不把 App 卡住
enum CommandProbe {
    struct Output {
        /// 超时被杀时为 nil
        let status: Int32?
        let data: Data
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    /// - input: 启动后写进标准输入，并保持打开直到结束；对方按行问答时用
    /// - until: 输出满足条件就提前结束。有些人的 shell 配置会留下后台进程占着管道，等不到正常结束
    static func run(
        _ executable: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval,
        input: String? = nil, until isComplete: (@Sendable (Data) -> Bool)? = nil
    ) -> Output? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let inputPipe = input.map { _ in Pipe() }
        process.standardInput = inputPipe ?? FileHandle.nullDevice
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
        if let input, let handle = inputPipe?.fileHandleForWriting {
            handle.ignoreBrokenPipe()
            try? handle.write(contentsOf: Data(input.utf8))
        }
        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
        pipe.fileHandleForReading.readabilityHandler = nil
        try? inputPipe?.fileHandleForWriting.close()
        // 输出收齐后给一点时间正常退出，不退就强制结束
        let deadline = Date().addingTimeInterval(timedOut ? 0 : 0.5)
        while process.isRunning, Date() < deadline { usleep(10_000) }
        let exited = !process.isRunning
        if !exited { kill(process.processIdentifier, SIGKILL) }
        return Output(status: exited ? process.terminationStatus : nil, data: lock.withLock { buffer })
    }
}

/// 还原用户在终端里的环境，以及他敲 claude / codex 时最后真正执行的是什么
/// 从访达启动的 App 拿不到 ~/.zshrc 里的 PATH、中转地址、密钥和网络代理，所以跑一次用户的 shell 取出来（VS Code 也是这么做的）
struct ShellEnvironment {
    /// 用户敲某个命令时的最终样子：别名、函数、包装脚本都已经展开
    struct Invocation {
        var environment: [String: String]?
        var arguments: [String] = []
        /// 别名里写死了程序位置时用它
        var path: String?
    }

    let variables: [String: String]
    fileprivate(set) var invocations: [String: Invocation] = [:]

    private static let mark = "__OFFERPILOT__"
    private static let commands = AgentEngine.allCases.map(\.rawValue)

    static func resolve() -> ShellEnvironment {
        let base = baseEnvironment()
        let shim = makeShim()
        defer { shim.map { try? FileManager.default.removeItem(at: $0) } }
        let end = Data("\(mark)end".utf8)
        for (shell, arguments, timeout) in attempts(shell: base["SHELL"] ?? "/bin/zsh") {
            let command = script(shell: (shell as NSString).lastPathComponent, shim: shim)
            let output = CommandProbe.run(shell, arguments + [command], environment: base, timeout: timeout) { $0.range(of: end) != nil }
            if let output, let result = parse(output.data, shim: shim?.path) { return result }
        }
        return ShellEnvironment(variables: base)
    }

    /// 先打印环境，再把同名垫片放到 PATH 最前面、照用户的习惯敲一遍 claude 和 codex
    /// 不管他用别名、函数还是临时环境变量，最后都会落到垫片上，由垫片交出当时的环境和参数
    private static func script(shell: String, shim: URL?) -> String {
        // 用 /bin/sh 包一层，各种 shell 都能照原样执行；-0 用空字符分隔，变量值里有换行也不会错
        func section(_ name: String) -> String { "/bin/sh -c 'echo; echo \(mark)\(name)'" }
        var lines = ["/bin/sh -c 'echo; echo \(mark)env; /usr/bin/env -0'"]
        if let shim, ["zsh", "bash", "fish"].contains(shell) {
            for name in commands { lines += [section("path.\(name)"), "command -v \(name)"] }
            lines.append("export PATH=\"\(shim.path):$PATH\"")
            // 放进子 shell：函数里用了 exec 也不会把后面的步骤一起带走
            for name in commands { lines.append(shell == "fish" ? "\(name) --version" : "(\(name) --version)") }
        }
        return (lines + [section("end")]).joined(separator: "; ")
    }

    /// 垫片目录：里面的 claude / codex 只打印收到的环境和参数，不做别的
    private static func makeShim() -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("offerpilot-shim-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        guard (try? files.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        for name in commands {
            let text = """
            #!/bin/sh
            printf '\\n\(mark)run.\(name)\\n'; /usr/bin/env -0
            printf '\\n\(mark)args.\(name)\\n'; printf '%s\\0' "$@"

            """
            let file = folder.appendingPathComponent(name).path
            guard files.createFile(atPath: file, contents: Data(text.utf8), attributes: [.posixPermissions: 0o700]) else { return nil }
        }
        return folder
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

    /// 按标记切成一段段；第一个标记之前可能有用户 shell 配置打印的欢迎语
    private static func parse(_ data: Data, shim: String?) -> ShellEnvironment? {
        let marks = data.ranges(of: Data(mark.utf8))
        var sections: [String: Data] = [:]
        for (index, range) in marks.enumerated() {
            let part = data[range.upperBound..<(index + 1 < marks.count ? marks[index + 1].lowerBound : data.endIndex)]
            guard let newline = part.firstIndex(of: UInt8(ascii: "\n")) else { continue }
            let name = String(decoding: part[..<newline], as: UTF8.self)
            // 函数里可能多次调用，以第一次为准
            if sections[name] == nil { sections[name] = part[part.index(after: newline)...] }
        }
        guard let variables = sections["env"].map(variables), variables["PATH"] != nil else { return nil }
        var result = ShellEnvironment(variables: cleaned(variables))
        for name in commands {
            var invocation = Invocation()
            if let run = sections["run.\(name)"].map(Self.variables), let path = run["PATH"] {
                var environment = cleaned(run)
                environment["PATH"] = path.split(separator: ":").filter { $0 != shim ?? "" }.joined(separator: ":")
                invocation.environment = environment
                // 最后一段空字符之后是无关输出；末尾的 --version 是我们自己加的
                let arguments = (sections["args.\(name)"] ?? Data()).split(separator: 0, omittingEmptySubsequences: false)
                    .dropLast().map { String(decoding: $0, as: UTF8.self) }
                invocation.arguments = arguments.last == "--version" ? arguments.dropLast() : arguments
            }
            // 形如 /opt/x/claude，或 alias claude='/opt/x/claude …'
            let location = String(decoding: sections["path.\(name)"] ?? Data(), as: UTF8.self)
            invocation.path = location.components(separatedBy: CharacterSet(charactersIn: " '\"=\n"))
                .first { $0.hasPrefix("/") && ($0 as NSString).lastPathComponent == name }
            result.invocations[name] = invocation
        }
        return result
    }

    private static func variables(_ data: Data) -> [String: String] {
        var result: [String: String] = [:]
        for entry in data.split(separator: 0) {
            let text = String(decoding: entry, as: UTF8.self).drop { $0 == "\n" }
            guard let equal = text.firstIndex(of: "=") else { continue }
            result[String(text[..<equal])] = String(text[text.index(after: equal)...])
        }
        return result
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

extension FileHandle {
    /// 对方已经退出时只让写入报错；系统默认会发信号把整个 App 一起结束掉
    func ignoreBrokenPipe() { _ = fcntl(fileDescriptor, F_SETNOSIGPIPE, 1) }
}
