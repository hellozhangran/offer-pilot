import SwiftUI
import AppKit

// MARK: - 浮层挂载

/// 浮层贴着谁弹出、做什么用
enum AgentPickerPlacement {
    /// 输入框左下角的入口：只切换，向上弹
    case composer
    /// 失败卡片：选中就重发，向下弹；不列刚失败的那条
    case retry(excluding: String?)
}

/// 子视图发给整页的「请在这里弹出面板」
private struct AgentPickerRequest {
    let anchor: Anchor<CGRect>
    let placement: AgentPickerPlacement
    let onSelect: (AgentConnection) -> Void
    let onClose: () -> Void
}

private struct AgentPickerKey: PreferenceKey {
    static let defaultValue: AgentPickerRequest? = nil
    static func reduce(value: inout AgentPickerRequest?, nextValue: () -> AgentPickerRequest?) { value = value ?? nextValue() }
}

extension View {
    /// 打开时以自己为锚点弹出选择面板；选中后先收起再回调
    func agentPicker(
        isOpen: Binding<Bool>, placement: AgentPickerPlacement, onSelect: @escaping (AgentConnection) -> Void
    ) -> some View {
        anchorPreference(key: AgentPickerKey.self, value: .bounds) { anchor in
            guard isOpen.wrappedValue else { return nil }
            return AgentPickerRequest(
                anchor: anchor, placement: placement,
                onSelect: { isOpen.wrappedValue = false; onSelect($0) },
                onClose: { isOpen.wrappedValue = false }
            )
        }
    }

    /// 负责画面板的整页容器
    func agentPickerHost() -> some View {
        overlayPreferenceValue(AgentPickerKey.self) { request in
            if let request {
                GeometryReader { proxy in AgentPickerLayer(request: request, rect: proxy[request.anchor], page: proxy.size) }
            }
        }
    }
}

/// 整页透明底（点空白处收起）+ 面板
private struct AgentPickerLayer: View {
    let request: AgentPickerRequest
    let rect: CGRect
    let page: CGSize
    private let chat = ChatController.shared

    init(request: AgentPickerRequest, rect: CGRect, page: CGSize) {
        self.request = request
        self.rect = rect
        self.page = page
    }

    var body: some View {
        let panel = panel
        let frame = Self.frame(for: request.placement, natural: panel.naturalHeight, rect: rect, page: page)
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: request.onClose)
            // Esc 收起
            Button("", action: request.onClose).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
            panel.frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
        }
    }

    private var panel: AgentPickerPanel {
        let all = chat.connections ?? []
        switch request.placement {
        case .composer:
            let isLost = chat.connection == nil && !all.isEmpty
            return AgentPickerPanel(
                title: "选择本机 AI", note: isLost ? "未找到之前的接入方式，请重新选择。" : nil,
                connections: all, selectedID: chat.connection?.id, startEngine: chat.connection?.engine, onSelect: request.onSelect
            )
        case .retry(let failedID):
            return AgentPickerPanel(
                title: "换一个 AI 重试", note: "选择后，会把上一条消息重新发给所选服务。",
                connections: all.filter { $0.id != failedID }, selectedID: nil,
                // 刚失败的程序多半换条路也不行，先看另一个
                startEngine: all.first { $0.id == failedID }.flatMap { failed in all.first { $0.engine != failed.engine }?.engine },
                onSelect: request.onSelect
            )
        }
    }

    /// 首选方向放得下就用，放不下换到空间更大的一侧；再不够就压低高度，列表自己滚动
    private static func frame(for placement: AgentPickerPlacement, natural: CGFloat, rect: CGRect, page: CGSize) -> CGRect {
        let gap: CGFloat = 8, margin: CGFloat = 12
        let above = rect.minY - gap - margin, below = page.height - rect.maxY - gap - margin
        var left = rect.minX, opensUp = natural > below && above > below
        if case .composer = placement {
            // 左边缘对齐入口，而不是输入框
            left += 71
            opensUp = natural <= above || above >= below
        }
        let width = min(476, page.width - margin * 2)
        let height = min(natural, max(120, opensUp ? above : below))
        return CGRect(
            x: max(margin, min(left, page.width - margin - width)),
            y: opensUp ? rect.minY - gap - height : rect.maxY + gap,
            width: width, height: height
        )
    }
}

// MARK: - 面板

/// 联动双栏：左栏选程序（只切换浏览范围），右栏列出它的接入方式；勾只表示当前选择，不代表已验证能用
private struct AgentPickerPanel: View {
    let title: String
    let note: String?
    let connections: [AgentConnection]
    let selectedID: String?
    /// 刚打开时左栏停在哪个程序
    let startEngine: AgentEngine?
    let onSelect: (AgentConnection) -> Void

    private let chat = ChatController.shared
    /// 左栏点过的程序；没点过就用 startEngine
    @State private var browsed: AgentEngine?
    /// 悬停或键盘聚焦在被截断的域名上时，显示完整主机名
    @State private var fullHost: String?

    init(
        title: String, note: String?, connections: [AgentConnection], selectedID: String?,
        startEngine: AgentEngine?, onSelect: @escaping (AgentConnection) -> Void
    ) {
        self.title = title
        self.note = note
        self.connections = connections
        self.selectedID = selectedID
        self.startEngine = startEngine
        self.onSelect = onSelect
    }

    private static let rowHeight: CGFloat = 36

    private var engines: [AgentEngine] {
        AgentEngine.allCases.filter { engine in connections.contains { $0.engine == engine } }
    }

    /// 右栏正在看哪个程序；重新检测后点过的程序可能没了，退回默认的
    private var shownEngine: AgentEngine? {
        [browsed, startEngine].compactMap { $0 }.first(where: engines.contains) ?? engines.first
    }

    /// 不受窗口限制时的高度：顶栏 49、说明 36、上下 16；行数取两栏里最多的，切换程序时面板不跳动
    var naturalHeight: CGFloat {
        if connections.isEmpty { return 242 }
        let rows = engines.map { engine in connections.filter { $0.engine == engine }.count } + [engines.count]
        return 49 + (note == nil ? 0 : 36) + 16 + CGFloat(rows.max() ?? 0) * Self.rowHeight
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        VStack(spacing: 0) {
            header.frame(height: 48)
            Theme.line.frame(height: 1)
            if connections.isEmpty {
                emptyGuide
            } else {
                if let note {
                    Text(note)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 18)
                        .frame(maxWidth: .infinity, minHeight: 35, maxHeight: 35, alignment: .leading)
                    Theme.line.frame(height: 1)
                }
                HStack(alignment: .top, spacing: 0) {
                    engineList
                    Theme.edge.frame(width: 1)
                    ScrollView { connectionList }.scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.card)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.edge, lineWidth: 1))
        .background(shape.fill(Theme.card).shadow(color: Theme.panelShadow, radius: 11, y: 7))
        // 贴在面板上方 3，折行时往上长，不挡标题栏
        .overlay(alignment: .top) {
            Color.clear.frame(height: 0).overlay(alignment: .bottomTrailing) { hostTip.offset(y: -3) }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            Spacer()
            Button { Task { await chat.detect(refresh: true) } } label: {
                HStack(spacing: 8) {
                    if chat.isDetecting {
                        ProgressView().controlSize(.mini).frame(width: 14)
                        Text("检测中…")
                    } else {
                        Image(systemName: "arrow.clockwise").font(.system(size: 12)).frame(width: 14)
                        Text("重新检测")
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(chat.isDetecting ? Theme.muted : Theme.secondary)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!chat.isDetecting)
        }
        .padding(.leading, 18)
        .padding(.trailing, 17)
    }

    /// 左栏：每个程序一行，点了只换右栏内容，不改当前选择
    private var engineList: some View {
        VStack(spacing: 0) {
            ForEach(engines, id: \.self) { engine in
                PickerRow(isSelected: engine == shownEngine) { browsed = engine } content: {
                    EngineIcon(engine: engine, size: 15).foregroundStyle(Theme.secondary).padding(.trailing, 8.5)
                    Text(engine.title).font(.system(size: 14)).foregroundStyle(Theme.text)
                    Spacer(minLength: 0)
                }
                .accessibilityLabel(engine.title)
            }
        }
        .padding(.vertical, 8)
        .frame(width: 144)
    }

    private var connectionList: some View {
        VStack(spacing: 0) {
            ForEach(connections.filter { $0.engine == shownEngine }) { connection in
                AgentConnectionRow(
                    connection: connection, isSelected: connection.id == selectedID,
                    isFailed: chat.failedIDs.contains(connection.id), fullHost: $fullHost
                ) { onSelect(connection) }
            }
        }
        .padding(.vertical, 8)
    }

    /// 什么都没找到：告诉用户装哪个、怎么登录
    private var emptyGuide: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("没有找到接入方式").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).frame(height: 20)
            Text("安装下列任一工具，在终端运行对应命令并按提示登录。").frame(height: 18).padding(.top, 6)
            command("codex login", tool: "Codex CLI", engine: .codex).padding(.top, 13)
            command("claude auth login", tool: "Claude Code", engine: .claude).padding(.top, 12)
            Text("登录完成后，点右上角的「重新检测」。").frame(height: 18).padding(.top, 18)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 16)
        .padding(.horizontal, 18)
    }

    private func command(_ text: String, tool: String, engine: AgentEngine) -> some View {
        HStack(spacing: 10) {
            EngineIcon(engine: engine, size: 17)
            Text(tool).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
            Spacer(minLength: 0)
            Text(text)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .padding(.horizontal, 13)
                .frame(width: 246, height: 28, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.group))
        }
        .frame(height: 28)
    }

    @ViewBuilder private var hostTip: some View {
        if let fullHost {
            Text(verbatim: fullHost)
                .font(.system(size: 12))
                .foregroundStyle(Theme.onBlack)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.black))
                .frame(maxWidth: 440, alignment: .trailing)
                .allowsHitTesting(false)
        }
    }
}

/// 两栏共用的行：整行可点，选中是整行灰底，不留边、不带圆角
private struct PickerRow<Content: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    init(isSelected: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.isSelected = isSelected
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) { content }
                .lineLimit(1)
                .padding(.horizontal, 14.5)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(isSelected ? Theme.picked : hovering ? Theme.group : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 右栏的一条接入方式
private struct AgentConnectionRow: View {
    let connection: AgentConnection
    let isSelected: Bool
    let isFailed: Bool
    @Binding var fullHost: String?
    let action: () -> Void

    @State private var hovering = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let service = connection.service
        let detail = isFailed ? "上次发送失败" : service.detail
        // 名字、间隔、来源合计 251：先给来源留够，剩下的给域名
        let detailWidth = (detail as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        let name = service.shortName(font: .systemFont(ofSize: 14), width: 251 - 9 - detailWidth)
        PickerRow(isSelected: isSelected, action: action) {
            Image(systemName: service.symbol).font(.system(size: 13)).foregroundStyle(Theme.secondary).frame(width: 15)
                .padding(.trailing, 8.5)
            Text(verbatim: name).font(.system(size: 14)).foregroundStyle(Theme.text)
            Text(detail).font(.system(size: 12)).foregroundStyle(isFailed ? Theme.red : Theme.muted).padding(.leading, 9)
            Spacer(minLength: 0)
            if isSelected {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary).frame(width: 13)
            }
        }
        .focused($isFocused)
        .onHover { hovering = $0 }
        .onChange(of: name != service.name && (hovering || isFocused)) { _, isShown in
            if isShown { fullHost = service.name } else if fullHost == service.name { fullHost = nil }
        }
        // 读屏念全名，不念截断后的
        .accessibilityLabel("\(service.name)，\(service.detail)\(isFailed ? "，上次发送失败" : "")")
    }
}

// MARK: - 输入框里的入口

/// 显示当前用哪个程序、发给谁；点开切换
struct AgentPickerButton: View {
    @Binding var isOpen: Bool
    private let chat = ChatController.shared

    init(isOpen: Binding<Bool>) { _isOpen = isOpen }

    var body: some View {
        let current = chat.connection
        Button { isOpen.toggle() } label: {
            HStack(spacing: 7) {
                icon(current).frame(width: 15, height: 15)
                HStack(spacing: 0) {
                    Text(verbatim: title(current))
                    if let current, chat.failedIDs.contains(current.id) { Text(" · 未连接").foregroundStyle(Theme.red) }
                }
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                if chat.connections != nil {
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 10)
                        .padding(.leading, 6)
                }
            }
            .foregroundStyle(isOpen ? Theme.text : Theme.secondary)
            .padding(.leading, 8)
            .padding(.trailing, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isOpen ? Theme.side : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        // 第一次还没查完，没有东西可选
        .allowsHitTesting(chat.connections != nil)
        .help(current.map { "\($0.engine.title) · \($0.service.name)，点击切换" } ?? "选择本机 AI")
    }

    @ViewBuilder private func icon(_ current: AgentConnection?) -> some View {
        if let current {
            EngineIcon(engine: current.engine, size: 15).foregroundStyle(Theme.secondary)
        } else if chat.connections == nil {
            ProgressView().controlSize(.mini)
        } else if chat.connections?.isEmpty == true {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.secondary)
        } else {
            Image(systemName: "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(Theme.red)
        }
    }

    private func title(_ current: AgentConnection?) -> String {
        guard let connections = chat.connections else { return "正在查找本机 AI…" }
        guard let current else { return connections.isEmpty ? "未找到本机 AI" : "找不到原接入方式，请重选" }
        // 中转要写明，聊天内容会经过这个域名
        var prefix = "\(current.engine.title) · "
        if case .relay = current.service { prefix += "中转 " }
        return prefix + current.service.shortName(font: .systemFont(ofSize: 13, weight: .medium), width: 200)
    }
}

/// 程序图标，颜色跟随外层
private struct EngineIcon: View {
    let engine: AgentEngine
    let size: CGFloat

    var body: some View {
        Image(engine == .codex ? "EngineCodex" : "EngineClaude")
            .renderingMode(.template)
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private extension Theme {
    /// 选中行灰底
    static let picked = dynamic(light: 0xE9E9EA, dark: 0x484A50)
    static let panelShadow = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor.black.withAlphaComponent(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.42 : 0.13)
    })
}

extension AgentService {
    fileprivate var symbol: String {
        switch self {
        case .relay: return "globe"
        case .configured: return "terminal"
        case .account: return "person.crop.circle"
        }
    }

    /// 放不下的域名从中间省略：先保住结尾完整的几级域名（最能说明是谁家的），再尽量多留开头
    func shortName(font: NSFont, width: CGFloat) -> String {
        func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: [.font: font]).width <= width }
        guard case .relay(let host) = self, !fits(host) else { return name }

        let labels = host.split(separator: ".").map(String.init)
        let head = String(host.prefix(7))
        // 结尾从长到短试，至少留两级；两级都放不下就按字符截
        var tail = labels.count > 2
            ? (1...(labels.count - 2)).lazy.map { labels.dropFirst($0).joined(separator: ".") }.first { fits("\(head)...\($0)") }
            : nil
        if tail == nil { tail = (1..<host.count).lazy.map { String(host.dropFirst($0)) }.first { fits("\(head)...\($0)") } }
        guard let tail else { return host }

        var best = head
        for count in 8..<max(9, host.count - tail.count) {
            let longer = String(host.prefix(count))
            guard fits("\(longer)...\(tail)") else { break }
            // 停在完整的一段上，不把单词切一半
            if ".-".contains(host[host.index(host.startIndex, offsetBy: count)]) { best = longer }
        }
        return best.trimmingCharacters(in: CharacterSet(charactersIn: ".-")) + "...\(tail)"
    }
}
