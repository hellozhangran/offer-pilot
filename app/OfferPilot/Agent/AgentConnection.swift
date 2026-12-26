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

/// 聊天内容会发给谁
enum AgentService {
    /// 中转代理，只留主机名
    case relay(host: String)
    /// 终端里配好的其他服务：云厂商、API Key、内置服务商
    case configured(String)
    /// 命令行里登录的账号
    case account(String, provider: String)

    /// 主行：域名、服务名或账号名
    var name: String {
        switch self {
        case .relay(let name), .configured(let name), .account(let name, _): return name
        }
    }

    /// 副行：这条是从哪来的
    var detail: String {
        switch self {
        case .relay: return "中转"
        case .configured: return "终端配置"
        case .account(_, let provider): return provider
        }
    }

    /// 地址里可能带密钥参数，所以只显示主机名
    static func relay(address: String) -> AgentService {
        guard let host = URL(string: address)?.host else { return .configured("自定义服务") }
        return ["localhost", "127.0.0.1", "::1"].contains(host) ? .configured("本机中转") : .relay(host: host)
    }
}

/// 一条能用的接入方式。同一个程序可能有两条：终端里配的中转 / API Key，和登录的订阅账号
/// 环境变量里含密钥，只留在内存里，不落盘、不打印
struct AgentConnection: Identifiable {
    enum Route: String {
        /// 跟终端里一致：shell 环境变量或命令行自己的配置文件指定的服务
        case configured
        /// 命令行里登录的账号，不带任何中转配置
        case account
    }

    let engine: AgentEngine
    let route: Route
    let service: AgentService
    let executable: String
    let arguments: [String]
    let environment: [String: String]
    /// 要带给 Claude Code 的少量设置；可能含取密钥的命令，运行时写进仅本人可读的临时文件
    var settings: [String: Any] = [:]

    var id: String { "\(engine.rawValue).\(route.rawValue)" }
}

/// 找出这台 Mac 上能用的 Codex 和 Claude Code，以及它们各自怎么接入
/// 只看本地配置，不会为了检测去消耗用户的额度；账号能不能用要等真正发消息才知道
enum AgentDetector {
    static func detect() -> [AgentConnection] {
        let environment = ShellEnvironment.resolve()
        // 两个程序互不影响，同时查更快
        var found: [[AgentConnection]] = [[], []]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            let result = index == 0 ? codex(environment) : claude(environment)
            lock.withLock { found[index] = result }
        }
        return found.flatMap { $0 }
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
        _ name: String, helpArguments: [String], required: [String], extra: [String], _ environment: [String: String]
    ) -> Tool? {
        let home = environment["HOME"] ?? NSHomeDirectory()
        // 终端 PATH 排第一，保证和用户自己敲命令用的是同一个
        var folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        folders += ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local",
                    "\(home)/.volta/bin", "\(home)/.bun/bin", "\(home)/.npm-global/bin", "\(home)/Library/pnpm"]
        folders += subfolders(of: "\(home)/.nvm/versions/node").map { "\($0)/bin" }
        var seen = Set<String>()
        for path in folders.map({ "\($0)/\(name)" }) + extra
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

    private static func codex(_ environment: [String: String]) -> [AgentConnection] {
        // 少了这几个参数就没法保证只读、不加载用户的 MCP 和钩子，宁可当作不可用
        guard let tool = tool(
            "codex", helpArguments: ["exec", "--help"], required: ["--json", "--sandbox", "--ignore-user-config"],
            extra: ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"], environment
        ) else { return [] }

        // 只需要读文字、写文字，工具能关的都关掉；不同版本的开关名不一样，只关它认识的
        let features = CommandProbe.run(tool.path, ["features", "list"], environment: tool.environment, timeout: 10)?.text ?? ""
        let known = Set(features.split(separator: "\n").compactMap { $0.split(separator: " ").first.map(String.init) })
        let disabled = ["shell_tool", "unified_exec", "apps", "plugins", "hooks", "multi_agent", "image_generation", "browser_use", "computer_use"]
            .filter(known.contains)
        var common = ["exec", "--json", "--sandbox", "read-only", "--ignore-user-config"]
        common += ["--ephemeral", "--skip-git-repo-check", "--ignore-rules"].filter(tool.supports)
        common += disabled.flatMap { ["--disable", $0] }
        common += ["-c", "approval_policy=\"never\"", "-c", "web_search=\"disabled\"", "-c", "model_reasoning_effort=\"low\""]

        let home = environment["CODEX_HOME"] ?? "\(environment["HOME"] ?? NSHomeDirectory())/.codex"
        let text = (try? String(contentsOfFile: "\(home)/config.toml", encoding: .utf8)) ?? ""
        var config = CodexConfig(TOMLReader.parse(text))
        // 凭证存钥匙串还是文件由用户配置决定，忽略配置后要补回来
        common += config.credentialArguments

        var result: [AgentConnection] = []
        if let configured = config.configuredRoute(environment: tool.environment) {
            result.append(AgentConnection(
                engine: .codex, route: .configured, service: configured.service, executable: tool.path,
                arguments: common + configured.arguments + ["-"],
                environment: tool.environment.merging(configured.environment) { $1 }
            ))
        }
        let status = CommandProbe.run(tool.path, ["login", "status"], environment: tool.environment, timeout: 10)
        if status?.status == 0 {
            // 账号路线不带中转配置；中转专用的模型名也不能带过去
            let model = result.isEmpty ? config.modelArguments : []
            let hasKey = (try? String(contentsOfFile: "\(home)/auth.json", encoding: .utf8))
                .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["OPENAI_API_KEY"] is String
            result.append(AgentConnection(
                engine: .codex, route: .account, service: .account(hasKey ? "OpenAI API Key" : "ChatGPT 账号", provider: "OpenAI"),
                executable: tool.path,
                arguments: common + model + ["-"],
                environment: tool.environment.filter { !["CODEX_API_KEY", "OPENAI_BASE_URL"].contains($0.key) }
            ))
        }
        return result
    }

    // MARK: - Claude Code

    private static func claude(_ environment: [String: String]) -> [AgentConnection] {
        let home = environment["HOME"] ?? NSHomeDirectory()
        let desktop = subfolders(of: "\(home)/Library/Application Support/Claude/claude-code")
            .map { "\($0)/claude.app/Contents/MacOS/claude" }
        guard let tool = tool(
            "claude", helpArguments: ["--help"],
            required: ["--print", "--output-format", "--tools", "--setting-sources", "--strict-mcp-config", "--system-prompt"],
            extra: desktop, environment
        ) else { return [] }

        var arguments = ["-p", "--output-format", "stream-json", "--verbose", "--tools", "", "--setting-sources", "",
                         "--strict-mcp-config", "--system-prompt", AgentProtocol.instructions]
        arguments += ["--include-partial-messages", "--disable-slash-commands", "--no-session-persistence"].filter(tool.supports)

        // 用户设置整体不加载（里面有钩子、插件），只挑出和「连哪个服务」有关的
        let folder = environment["CLAUDE_CONFIG_DIR"] ?? "\(home)/.claude"
        let user = (try? Data(contentsOf: URL(fileURLWithPath: "\(folder)/settings.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let config = ClaudeConfig(settings: user, shell: tool.environment)

        var result: [AgentConnection] = []
        if let service = config.service {
            result.append(AgentConnection(
                engine: .claude, route: .configured, service: service, executable: tool.path,
                arguments: arguments, environment: config.environment, settings: config.connectionSettings
            ))
        }
        let status = CommandProbe.run(tool.path, ["auth", "status"], environment: config.accountEnvironment, timeout: 10)
        if ClaudeConfig.hasAccount(status: status, isConfigured: config.service != nil) {
            result.append(AgentConnection(
                engine: .claude, route: .account, service: .account("Claude 账号", provider: "Anthropic"),
                executable: tool.path,
                arguments: arguments, environment: config.accountEnvironment,
                // 有中转时设置里的模型名多半是给中转用的，不带到账号这边
                settings: result.isEmpty ? config.connectionSettings : [:]
            ))
        }
        return result
    }
}

/// 从 ~/.codex/config.toml 里取出「连哪个服务」，其余（MCP、通知、权限）一概不要
struct CodexConfig {
    private let root: TOMLValue

    init(_ root: TOMLValue) { self.root = root }

    /// 旧版 profile 里的设置优先于顶层
    private func setting(_ key: String) -> TOMLValue? {
        if let profile = root["profile"]?.string, let value = root["profiles"]?[profile]?[key] { return value }
        return root[key]
    }

    var modelArguments: [String] { setting("model").map { ["-c", "model=\($0.inline)"] } ?? [] }

    var credentialArguments: [String] {
        setting("cli_auth_credentials_store").map { ["-c", "cli_auth_credentials_store=\($0.inline)"] } ?? []
    }

    /// 自定义服务商、改过的官方地址、环境变量里的 API Key，三种都算「终端里配好的服务」
    mutating func configuredRoute(environment: [String: String]) -> (service: AgentService, arguments: [String], environment: [String: String])? {
        if let id = setting("model_provider")?.string, id != "openai" {
            guard case .table(var provider)? = root["model_providers"]?[id] else {
                // 没有自定义表的是 Codex 内置服务商，例如 ollama
                return (.configured(id), ["-c", "model_provider=\(TOMLValue.quoted(id))"] + modelArguments, [:])
            }
            let extra = Self.moveSecrets(outOf: &provider)
            let service = provider["base_url"]?.string.map(AgentService.relay(address:)) ?? .configured(provider["name"]?.string ?? id)
            return (
                service,
                ["-c", "model_provider=\"offerpilot\"", "-c", "model_providers.offerpilot=\(TOMLValue.table(provider).inline)"] + modelArguments,
                extra
            )
        }
        if let url = setting("openai_base_url") {
            return (.relay(address: url.string ?? ""), ["-c", "openai_base_url=\(url.inline)"] + modelArguments, [:])
        }
        if environment["CODEX_API_KEY"]?.isEmpty == false { return (.configured("OpenAI API Key"), modelArguments, [:]) }
        return nil
    }

    /// 直接写在配置里的密钥改走环境变量：命令行参数对本机所有进程可见，不能放密钥
    private static func moveSecrets(outOf provider: inout [String: TOMLValue]) -> [String: String] {
        var environment: [String: String] = [:]
        if let token = provider.removeValue(forKey: "experimental_bearer_token")?.string, provider["env_key"] == nil {
            environment["OFFERPILOT_PROVIDER_TOKEN"] = token
            provider["env_key"] = .string("OFFERPILOT_PROVIDER_TOKEN")
        }
        if case .table(let headers)? = provider.removeValue(forKey: "http_headers") {
            var names: [String: TOMLValue] = [:]
            if case .table(let existing)? = provider["env_http_headers"] { names = existing }
            for (index, header) in headers.sorted(by: { $0.key < $1.key }).enumerated() {
                guard let value = header.value.string else { continue }
                environment["OFFERPILOT_PROVIDER_HEADER_\(index)"] = value
                names[header.key] = .string("OFFERPILOT_PROVIDER_HEADER_\(index)")
            }
            provider["env_http_headers"] = .table(names)
        }
        return environment
    }
}

/// Claude Code 的接入方式：shell 环境变量 + ~/.claude/settings.json，后者优先（与 Claude Code 自己的规则一致）
struct ClaudeConfig {
    /// 跟终端一致的完整环境
    let environment: [String: String]
    /// 只用登录账号时的环境：去掉一切改变服务或模型的变量
    let accountEnvironment: [String: String]
    /// 配置的服务；nil 表示没配，只能用登录账号
    let service: AgentService?
    /// 需要原样带给 Claude Code 的设置
    let connectionSettings: [String: Any]

    /// 取密钥的命令、云厂商登录刷新、模型
    private static let settingKeys = ["apiKeyHelper", "awsAuthRefresh", "awsCredentialExport", "gcpAuthRefresh", "model", "modelOverrides"]

    init(settings: [String: Any], shell: [String: String]) {
        var merged = shell
        for (key, value) in settings["env"] as? [String: Any] ?? [:] {
            merged[key] = value as? String ?? "\(value)"
        }
        environment = merged
        accountEnvironment = shell.filter { key, _ in
            !key.hasPrefix("ANTHROPIC_") && !key.hasPrefix("CLAUDE_CODE_USE_")
                && !["CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_SUBAGENT_MODEL"].contains(key)
        }
        connectionSettings = settings.filter { Self.settingKeys.contains($0.key) }
        service = Self.service(merged, helper: settings["apiKeyHelper"] is String)
    }

    private static func service(_ environment: [String: String], helper: Bool) -> AgentService? {
        func has(_ key: String) -> Bool { environment[key]?.trimmed.isEmpty == false }
        func isOn(_ key: String) -> Bool { ["1", "true", "yes", "on"].contains(environment[key]?.trimmed.lowercased() ?? "") }
        if isOn("CLAUDE_CODE_USE_BEDROCK") { return .configured("Amazon Bedrock") }
        if isOn("CLAUDE_CODE_USE_VERTEX") { return .configured("Google Vertex AI") }
        if isOn("CLAUDE_CODE_USE_FOUNDRY") { return .configured("Microsoft Foundry") }
        if has("ANTHROPIC_BASE_URL"), let url = environment["ANTHROPIC_BASE_URL"], URL(string: url)?.host != "api.anthropic.com" {
            return .relay(address: url)
        }
        if has("ANTHROPIC_AUTH_TOKEN") || has("ANTHROPIC_API_KEY") || helper { return .configured("Anthropic API Key") }
        return has("CLAUDE_CODE_OAUTH_TOKEN") ? .configured("Claude 订阅令牌") : nil
    }

    /// 是否登录过账号；旧版没有 auth status 时，没配别的服务就先当作登录了，由真实回复说明问题
    static func hasAccount(status: CommandProbe.Output?, isConfigured: Bool) -> Bool {
        guard let status, let info = try? JSONSerialization.jsonObject(with: status.data) as? [String: Any],
              let loggedIn = info["loggedIn"] as? Bool else { return !isConfigured }
        if info["storedClaudeAiLogin"] as? Bool == true { return true }
        return loggedIn && (!isConfigured || info["authMethod"] as? String == "claude.ai")
    }
}
