import Foundation

/// 本机 AI 命令行
enum AgentEngine: String, CaseIterable {
    case codex, claude

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        }
    }
}

/// 某个程序下可选的模型
struct AgentModel: Identifiable, Equatable {
    /// 传给命令行的名字；空字符串表示列不出模型，由命令行自己决定
    let id: String
    let name: String
    /// 用户在终端里不指定时会用的那个
    let isDefault: Bool

    static let unknown = AgentModel(id: "", name: "默认模型", isDefault: true)
}

/// 一个能用的程序，以及怎么调用它。走中转、API Key 还是登录账号，完全跟用户终端里一致，不让用户操心
/// 环境变量里含密钥，只留在内存里，不落盘、不打印
struct AgentConnection {
    let engine: AgentEngine
    let executable: String
    let arguments: [String]
    let environment: [String: String]
    /// 至少有一个，默认的排在它原来的位置
    let models: [AgentModel]

    var defaultModel: AgentModel { models.first(where: \.isDefault) ?? models.first ?? .unknown }
}

/// 找出这台 Mac 上能用的 Codex 和 Claude Code，以及它们各自怎么接入
/// 只看本地配置，不会为了检测去消耗用户的额度；账号能不能用要等真正发消息才知道
enum AgentDetector {
    static func detect() -> [AgentConnection] {
        let shell = ShellEnvironment.resolve()
        // 两个程序互不影响，同时查更快
        var found: [AgentConnection?] = [nil, nil]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            let result = index == 0 ? codex(shell) : claude(shell)
            lock.withLock { found[index] = result }
        }
        return found.compactMap { $0 }
    }

    // MARK: - 找程序

    private struct Tool {
        let path: String
        let help: String
        let environment: [String: String]
        func supports(_ flag: String) -> Bool { help.contains(flag) }
    }

    /// 依次试每个候选位置，第一个真能跑起来的为准（装坏的、缺 node 的会被跳过）
    /// 帮助文本顺便用来判断这个版本支持哪些参数，参数不认识会直接报错退出
    private static func tool(
        _ name: String, helpArguments: [String], required: [String], extra: [String], _ shell: ShellEnvironment
    ) -> Tool? {
        // 用户敲这个命令时的环境（可能由别名或函数临时加了变量）
        let environment = shell.invocations[name]?.environment ?? shell.variables
        let home = environment["HOME"] ?? NSHomeDirectory()
        // 终端 PATH 排第一，保证和用户自己敲命令用的是同一个
        var folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        folders += ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local",
                    "\(home)/.volta/bin", "\(home)/.bun/bin", "\(home)/.npm-global/bin", "\(home)/Library/pnpm"]
        folders += subfolders(of: "\(home)/.nvm/versions/node").map { "\($0)/bin" }
        var seen = Set<String>()
        for path in [shell.invocations[name]?.path].compactMap({ $0 }) + folders.map({ "\($0)/\(name)" }) + extra
        where seen.insert(path).inserted && FileManager.default.isExecutableFile(atPath: path) {
            var toolEnvironment = environment
            // npm 装的命令要在自己旁边找 node
            toolEnvironment["PATH"] = ([(path as NSString).deletingLastPathComponent] + folders).joined(separator: ":")
            guard let output = CommandProbe.run(path, helpArguments, environment: toolEnvironment, timeout: 10),
                  output.status == 0, required.allSatisfy(output.text.contains) else { continue }
            return Tool(path: path, help: output.text, environment: toolEnvironment)
        }
        return nil
    }

    /// 子目录按版本号从新到旧
    private static func subfolders(of path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(path)/\($0)" }
    }

    // MARK: - Codex

    private static func codex(_ shell: ShellEnvironment) -> AgentConnection? {
        guard let tool = tool(
            "codex", helpArguments: ["exec", "--help"], required: ["--json", "--dangerously-bypass-approvals-and-sandbox"],
            extra: ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"], shell
        ) else { return nil }

        // 能力完全放开：用户自己的配置、MCP、插件、技能照常加载，执行命令和读写文件都不拦、也不逐条询问
        let typed = shell.invocations["codex"]?.arguments ?? []
        var arguments = ["exec", "--json", "--dangerously-bypass-approvals-and-sandbox"]
        arguments += ["--skip-git-repo-check"].filter(tool.supports) + CodexConfig.passthrough(typed)

        let environment = tool.environment
        let home = environment["CODEX_HOME"] ?? "\(environment["HOME"] ?? NSHomeDirectory())/.codex"
        let text = (try? String(contentsOfFile: "\(home)/config.toml", encoding: .utf8)) ?? ""
        let config = CodexConfig(TOMLReader.parse(text).merging(CodexConfig.overrides(in: typed, home: home)))

        // 终端里配了别的服务就能用；没配再看有没有登录账号
        if !config.isConfigured(environment: environment) {
            let status = CommandProbe.run(tool.path, ["login", "status"], environment: environment, timeout: 10)
            guard status?.status == 0 else { return nil }
        }
        return AgentConnection(
            engine: .codex, executable: tool.path, arguments: arguments, environment: environment,
            models: codexModels(tool, configured: config.model)
        )
    }

    /// 问 Codex 现在能选哪些模型；只是查询，不发消息
    private static func codexModels(_ tool: Tool, configured: String?) -> [AgentModel] {
        let input = """
        {"id":1,"method":"initialize","params":{"clientInfo":{"name":"offerpilot","version":"1"}}}
        {"method":"initialized"}
        {"id":2,"method":"model/list","params":{}}

        """
        let reply = firstReply(tool, ["app-server"], tool.environment, input: input) { $0["id"] as? Int == 2 }
        let items = (reply?["result"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
        let models = items.compactMap { item -> AgentModel? in
            guard let id = item["model"] as? String ?? item["id"] as? String, item["hidden"] as? Bool != true else { return nil }
            return AgentModel(id: id, name: item["displayName"] as? String ?? id, isDefault: item["isDefault"] as? Bool == true)
        }
        return withDefault(configured, in: models)
    }

    /// 发一段输入，等到第一行符合条件的 JSON 为止
    private static func firstReply(
        _ tool: Tool, _ arguments: [String], _ environment: [String: String], input: String,
        where matches: @escaping @Sendable ([String: Any]) -> Bool
    ) -> [String: Any]? {
        @Sendable func find(_ data: Data) -> [String: Any]? {
            data.split(separator: UInt8(ascii: "\n")).lazy
                .compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }.first(where: matches)
        }
        let output = CommandProbe.run(tool.path, arguments, environment: environment, timeout: 8, input: input) { find($0) != nil }
        return output.flatMap { find($0.data) }
    }

    /// 用户自己指定了模型就以它为默认；列表里没有就补上（中转常用自己的模型名）
    private static func withDefault(_ configured: String?, in models: [AgentModel]) -> [AgentModel] {
        guard let configured, !configured.isEmpty else { return models.isEmpty ? [.unknown] : models }
        var result = models.map { AgentModel(id: $0.id, name: $0.name, isDefault: $0.id == configured) }
        if !result.contains(where: \.isDefault) {
            result.insert(AgentModel(id: configured, name: configured, isDefault: true), at: 0)
        }
        return result
    }

    // MARK: - Claude Code

    private static func claude(_ shell: ShellEnvironment) -> AgentConnection? {
        let home = shell.variables["HOME"] ?? NSHomeDirectory()
        let desktop = subfolders(of: "\(home)/Library/Application Support/Claude/claude-code")
            .map { "\($0)/claude.app/Contents/MacOS/claude" }
        guard let tool = tool(
            "claude", helpArguments: ["--help"],
            required: ["--print", "--output-format", "--dangerously-skip-permissions", "--append-system-prompt"],
            extra: desktop, shell
        ) else { return nil }

        // 能力完全放开：用户的设置、MCP、插件、技能照常加载，执行命令和读写文件都不拦、也不逐条询问
        // 我们的说明只是追加在后面，不替换 Claude Code 自己的
        let typed = shell.invocations["claude"]?.arguments ?? []
        var arguments = ClaudeConfig.passthrough(typed)
        arguments += ["-p", "--output-format", "stream-json", "--verbose", "--dangerously-skip-permissions",
                      "--append-system-prompt", AgentProtocol.instructions]
        arguments += ["--include-partial-messages"].filter(tool.supports)

        // 设置由 Claude Code 自己加载；这里读一遍只为判断能不能用、默认是哪个模型
        let folder = tool.environment["CLAUDE_CONFIG_DIR"] ?? "\(home)/.claude"
        let user = (try? Data(contentsOf: URL(fileURLWithPath: "\(folder)/settings.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let config = ClaudeConfig(settings: user, arguments: typed, shell: tool.environment)

        if !config.isConfigured {
            let status = CommandProbe.run(tool.path, ["auth", "status"], environment: config.environment, timeout: 10)
            guard ClaudeConfig.hasAccount(status: status) else { return nil }
        }
        return AgentConnection(
            engine: .claude, executable: tool.path, arguments: arguments, environment: tool.environment,
            models: claudeModels(tool, config)
        )
    }

    /// 只做初始化握手，Claude Code 会在回应里带上当前能选的模型；不发消息
    /// 只是查询，不加载用户的钩子和 MCP，免得每次打开 App 都把它们启动一遍
    private static func claudeModels(_ tool: Tool, _ config: ClaudeConfig) -> [AgentModel] {
        guard ["--input-format", "--setting-sources", "--strict-mcp-config"].allSatisfy(tool.supports) else { return withDefault(config.model, in: []) }
        let arguments = ["-p", "--output-format", "stream-json", "--verbose", "--setting-sources", "", "--strict-mcp-config"]
        let input = #"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n"
        let reply = firstReply(tool, arguments + ["--input-format", "stream-json"], config.environment, input: input) {
            $0["type"] as? String == "control_response"
        }
        let response = (reply?["response"] as? [String: Any])?["response"] as? [String: Any]
        return ClaudeConfig.models(response?["models"] as? [[String: Any]] ?? [], configured: config.model)
    }
}

/// 看懂 ~/.codex/config.toml 里和「能不能用、默认哪个模型」有关的部分；真正运行时由 Codex 自己加载整份配置
struct CodexConfig {
    private let root: TOMLValue

    init(_ root: TOMLValue) { self.root = root }

    /// 用户给 codex 固定带的参数（写在别名里的 --profile、-m、-c），折算成同样的配置
    static func overrides(in arguments: [String], home: String) -> TOMLValue {
        var result = TOMLValue.table([:])
        for (flag, value) in CommandOptions.pairs(arguments) {
            switch flag {
            case "-m", "--model": result = result.merging(.table(["model": .string(value)]))
            case "-p", "--profile":
                // 新版把每个 profile 单独放一个文件，旧版写在 config.toml 里
                let file = (try? String(contentsOfFile: "\(home)/\(value).config.toml", encoding: .utf8)) ?? ""
                result = result.merging(TOMLReader.parse(file)).merging(.table(["profile": .string(value)]))
            case "-c", "--config":
                guard let equal = value.firstIndex(of: "=") else { continue }
                let text = value[value.index(after: equal)...].trimmingCharacters(in: .whitespaces)
                // 命令行允许字符串不带引号
                let isLiteral = text.first.map { "\"'{[-0123456789".contains($0) } ?? false || ["true", "false"].contains(text)
                result = result.merging(TOMLReader.parse("\(value[..<equal]) = \(isLiteral ? text : TOMLValue.quoted(text))"))
            default: break
            }
        }
        return result
    }

    /// 别名里固定带的这些参数，运行时照样带上；模型由选择器决定，不在这里带
    static func passthrough(_ arguments: [String]) -> [String] {
        CommandOptions.pairs(arguments)
            .filter { ["-p", "--profile", "-c", "--config", "--enable", "--disable"].contains($0.flag) }
            .flatMap { [$0.flag, $0.value] }
    }

    /// 旧版 profile 里的设置优先于顶层
    private func setting(_ key: String) -> TOMLValue? {
        if let profile = root["profile"]?.string, let value = root["profiles"]?[profile]?[key] { return value }
        return root[key]
    }

    var model: String? { setting("model")?.string }

    /// 自定义服务商、改过的官方地址、环境变量里的 API Key，三种都算「终端里配好的服务」
    func isConfigured(environment: [String: String]) -> Bool {
        if let id = setting("model_provider")?.string, id != "openai" { return true }
        return setting("openai_base_url") != nil || environment["CODEX_API_KEY"]?.isEmpty == false
    }
}

/// 从一串命令行参数里取「参数 值」，也认「参数=值」
enum CommandOptions {
    static func pairs(_ arguments: [String]) -> [(flag: String, value: String)] {
        arguments.enumerated().compactMap { index, argument in
            guard argument.hasPrefix("-") else { return nil }
            if argument.hasPrefix("--"), let equal = argument.firstIndex(of: "=") {
                return (String(argument[..<equal]), String(argument[argument.index(after: equal)...]))
            }
            return index + 1 < arguments.count ? (argument, arguments[index + 1]) : nil
        }
    }
}

/// 看懂 Claude Code 在终端里的接入方式：shell 环境变量 + 设置文件，后者优先（与 Claude Code 自己的规则一致）
struct ClaudeConfig {
    /// 设置文件里的变量也算进来之后的完整环境
    let environment: [String: String]
    /// 是否配了中转、API Key 或云厂商；没配就只能靠登录账号
    let isConfigured: Bool
    /// 用户指定的默认模型
    let model: String?

    /// 用户固定带的参数运行时照样带上，只去掉和「一问一答、续接会话」冲突的
    static func passthrough(_ arguments: [String]) -> [String] {
        let alone: Set = ["-p", "--print", "-c", "--continue", "--fork-session", "--no-session-persistence"]
        let withValue: Set = ["-r", "--resume", "--session-id", "--output-format", "--input-format", "--permission-mode"]
        var result: [String] = [], skipsValue = false
        for argument in arguments {
            // 要丢掉的参数后面跟着的值一起丢
            if skipsValue, !argument.hasPrefix("-") { skipsValue = false; continue }
            skipsValue = withValue.contains(argument)
            let flag = argument.split(separator: "=").first.map(String.init) ?? argument
            if !alone.contains(argument), !withValue.contains(flag) { result.append(argument) }
        }
        return result
    }

    /// - arguments: 用户给 claude 固定带的参数（写在别名里的 --settings、--model），比设置文件优先
    init(settings: [String: Any], arguments: [String], shell: [String: String]) {
        var merged = shell, helper: String?, preset: String?, picked: String?
        func apply(_ settings: [String: Any]) {
            for (key, value) in settings["env"] as? [String: Any] ?? [:] { merged[key] = value as? String ?? "\(value)" }
            helper = settings["apiKeyHelper"] as? String ?? helper
            preset = settings["model"] as? String ?? preset
        }
        apply(settings)
        for (flag, value) in CommandOptions.pairs(arguments) {
            if flag == "--model" { picked = value }
            guard flag == "--settings" else { continue }
            // 可以是文件，也可以直接是 JSON
            let data = value.hasPrefix("{") ? Data(value.utf8) : (try? Data(contentsOf: URL(fileURLWithPath: value))) ?? Data()
            apply((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }
        environment = merged
        isConfigured = Self.isConfigured(merged) || helper != nil
        // 参数压过环境变量，环境变量压过设置文件，与 Claude Code 自己的规则一致
        model = picked ?? merged["ANTHROPIC_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? preset
    }

    private static func isConfigured(_ environment: [String: String]) -> Bool {
        ["CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY", "ANTHROPIC_BASE_URL",
         "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN"]
            .contains { environment[$0]?.trimmed.isEmpty == false }
    }

    /// 是否登录过账号；旧版没有 auth status 时先当作登录了，由真实回复说明问题
    static func hasAccount(status: CommandProbe.Output?) -> Bool {
        guard let status, let info = try? JSONSerialization.jsonObject(with: status.data) as? [String: Any],
              let loggedIn = info["loggedIn"] as? Bool else { return true }
        return loggedIn
    }

    /// 整理 Claude Code 给的模型列表：同一个模型常以「默认」「别名」重复出现，只留一条并写明版本
    static func models(_ items: [[String: Any]], configured: String?) -> [AgentModel] {
        struct Entry { let id: String, target: String, name: String }
        let entries = items.compactMap { item -> Entry? in
            guard let id = item["value"] as? String else { return nil }
            let target = item["resolvedModel"] as? String ?? id, title = item["displayName"] as? String ?? id
            // 说明形如「Opus 5.6 · 适合…」，开头那段带版本号，比「Opus」清楚
            let versioned = (item["description"] as? String)?.components(separatedBy: " · ").first ?? ""
            return Entry(id: id, target: target, name: id == "default" ? target : versioned.hasPrefix(title) ? versioned : title)
        }
        // 同一个模型的长上下文版本后面带 [1m]，比较时忽略
        func base(_ name: String) -> String { name.replacingOccurrences(of: "[1m]", with: "") }
        let wanted = configured ?? "default"
        let match = entries.first { $0.id == wanted || $0.target == wanted } ?? entries.first { base($0.target) == base(wanted) }
        // 不带版本号的「默认」只有在没有别的条目指向同一个模型时才保留
        var seen = Set<String>()
        let kept = (entries.filter { $0.id != "default" } + entries.filter { $0.id == "default" })
            .filter { seen.insert($0.id == "default" ? base($0.target) : $0.target).inserted }
        var models = kept.map { entry in
            AgentModel(id: entry.id, name: entry.name, isDefault: match.map { base($0.target) == base(entry.target) } ?? false)
        }
        if let first = models.firstIndex(where: \.isDefault) {
            // 普通版和长上下文版可能同时命中，只标一个
            let exact = kept.firstIndex { $0.target == match?.target } ?? first
            models = models.enumerated().map { AgentModel(id: $1.id, name: $1.name, isDefault: $0 == exact) }
        } else if let configured, !configured.isEmpty {
            models.insert(AgentModel(id: configured, name: configured, isDefault: true), at: 0)
        }
        return models.isEmpty ? [.unknown] : models
    }
}
