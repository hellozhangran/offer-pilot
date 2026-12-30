import SwiftUI
import SwiftData

/// 右侧显示的页面
enum AppSection: Equatable {
    /// nil 是还没开口的新对话
    case chat(UUID?)
    case board
    case interviews
    /// 某场面试的文稿
    case transcript(UUID)
    case settings
}

/// 主界面：左侧单层侧栏 + 右侧页面（标题栏隐藏，内容铺到顶部）；打开就是新对话
struct RootView: View {
    @State private var section = AppSection.chat(nil)
    @State private var sidebarVisible = true
    @Query(sort: \Conversation.updatedAt, order: .reverse) private var conversations: [Conversation]
    @Environment(\.modelContext) private var context
    private let interviews = InterviewStore.shared
    private let router = AppRouter.shared

    var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                Sidebar(selection: $section, conversations: conversations)
                    .transition(.move(edge: .leading))
            }
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Theme.paper)
        }
        // 折叠按钮与红绿灯同一行：展开时贴侧栏右上角，收起时跟在红绿灯右侧
        .overlay(alignment: .topLeading) {
            SidebarToggleButton {
                withAnimation(.easeInOut(duration: 0.2)) { sidebarVisible.toggle() }
            }
            .padding(.top, 7)
            .padding(.leading, sidebarVisible ? Sidebar.width - 44 : 80)
        }
        .ignoresSafeArea()
        .onAppear(perform: follow)
        .onChange(of: router.pending) { follow() }
    }

    /// 处理从浮条发来的跳转
    private func follow() {
        guard case .review(let id) = router.pending else { return }
        router.pending = nil
        if let record = interviews.record(id) { review(record) }
    }

    /// 去复盘：已经复盘过就回到那个对话，否则新开一个
    private func review(_ record: InterviewRecord) {
        section = .chat(ChatController.shared.review(record, context: context).id)
    }

    @ViewBuilder private var page: some View {
        switch section {
        case .chat(let id):
            ChatView(
                conversation: conversations.first { $0.id == id },
                // 侧栏收起后标题要让开红绿灯和折叠按钮
                titleInset: sidebarVisible ? 32 : 116
            ) { section = .chat($0.id) }
                // 换对话时重置输入框和滚动位置
                .id(id)
        case .board: BoardView()
        case .interviews: InterviewView { section = .transcript($0.id) }
        case .transcript(let id):
            if let record = interviews.record(id) {
                TranscriptView(record: record, onBack: { section = .interviews }, onReview: { review(record) }).id(id)
            } else {
                InterviewView { section = .transcript($0.id) }
            }
        case .settings: SettingsView()
        }
    }
}

/// 左侧栏：Logo + 新建对话 + 看板（有数据才出现）+ 面试 + 历史对话 + 底部设置
private struct Sidebar: View {
    static let width: CGFloat = 206

    @Binding var selection: AppSection
    let conversations: [Conversation]
    @Query private var jobs: [JobApplication]
    @Environment(\.modelContext) private var context
    /// 等用户确认要删的对话；只留编号和标题，删完后弹窗收起时不会再去读已删的数据
    @State private var deleting: (id: UUID, title: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image("LogoMark").resizable().frame(width: 24, height: 24)
                Text("OfferPilot")
                    .font(.system(size: 21, weight: .bold))
                    .kerning(-0.65)
                    .foregroundStyle(Theme.text)
            }
            .padding(.leading, 6)
            .frame(height: 54)

            Button { selection = .chat(nil) } label: {
                Label("新建对话", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle(height: 38, horizontalPadding: 0))
            .padding(.top, 10)
            .padding(.bottom, 20)

            VStack(spacing: 4) {
                // 还没记下任何岗位时不出现；正停在看板页时保留，避免删完最后一张卡片入口突然消失
                if !jobs.isEmpty || selection == .board {
                    NavRow(icon: "rectangle.split.3x1", title: "投递看板", count: jobs.count, isSelected: selection == .board) {
                        selection = .board
                    }
                }
                NavRow(icon: "waveform", title: "面试", isSelected: isInterview) { selection = .interviews }
            }

            if conversations.isEmpty {
                Spacer()
            } else {
                Text("历史对话")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .padding(.leading, 12)
                    .frame(height: 24)
                    .padding(.top, 26)
                    .padding(.bottom, 4)
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        ForEach(conversations) { conversation in
                            NavRow(
                                title: conversation.title, isSelected: selection == .chat(conversation.id),
                                onDelete: { deleting = (conversation.id, conversation.title) }
                            ) {
                                selection = .chat(conversation.id)
                            }
                        }
                    }
                    // 给选中行的阴影留位置，否则会被裁掉
                    .padding(.vertical, 2)
                }
                .padding(.bottom, 10)
            }

            NavRow(icon: "gearshape", title: "设置", isSelected: selection == .settings) { selection = .settings }
        }
        // 顶部留出红绿灯按钮的位置
        .padding(.top, 48)
        .padding(.horizontal, 16)
        .padding(.bottom, 18)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.side)
        .confirmationDialog(
            "删除「\(deleting?.title ?? "")」？",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { target in
            Button("删除", role: .destructive) { delete(target.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("聊天内容删除后无法恢复，看板上的岗位会保留。")
        }
    }

    private var isInterview: Bool {
        if case .transcript = selection { return true }
        return selection == .interviews
    }

    /// 删除一个对话；正停在它上面时先回到新对话，免得页面还在显示已删的内容
    private func delete(_ id: UUID) {
        guard let conversation = conversations.first(where: { $0.id == id }) else { return }
        if selection == .chat(id) { selection = .chat(nil) }
        ChatController.shared.delete(conversation, context: context)
    }
}

/// 侧栏折叠/展开按钮，快捷键 ⌃⌘S（macOS 通用的侧栏快捷键）
private struct SidebarToggleButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 15))
                .foregroundStyle(Theme.muted)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.hover : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .keyboardShortcut("s", modifiers: [.control, .command])
        .help("折叠 / 展开侧栏")
    }
}

/// 侧栏的一行：导航项带图标，历史对话只有标题；选中是带浅阴影的白底
/// 传了 onDelete 的行，鼠标移上去右侧出现 ×，右键菜单里也能删
private struct NavRow: View {
    var icon: String?
    let title: String
    var count: Int?
    let isSelected: Bool
    var onDelete: (() -> Void)?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let icon { Image(systemName: icon).font(.system(size: 14)).frame(width: 17) }
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if let count {
                    Text("\(count)").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                }
            }
            .font(.system(size: icon == nil ? 13 : 14, weight: isSelected ? .medium : .regular))
            .foregroundStyle(isSelected ? Theme.text : Theme.secondary)
            .padding(.leading, 12)
            // 露出 × 时标题提前截断，不和它重叠
            .padding(.trailing, hovering && onDelete != nil ? 34 : 12)
            .frame(height: icon == nil ? 36 : 38)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.selected)
                        .shadow(color: Color(red: 0.04, green: 0.06, blue: 0.12).opacity(0.065), radius: 1.5, y: 1)
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                } else if hovering {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.hover)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if hovering, let onDelete { DeleteButton(action: onDelete).padding(.trailing, 7) }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if let onDelete { Button("删除对话", role: .destructive, action: onDelete) }
        }
    }
}

/// 历史对话行尾的 ×
private struct DeleteButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(hovering ? Theme.text : Theme.muted)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.track : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("删除对话")
        .accessibilityLabel("删除对话")
    }
}
