import SwiftUI
import SwiftData

/// 模块导航项
enum AppSection: String, CaseIterable, Identifiable {
    case board
    case subtitles
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .board: return "投递看板"
        case .subtitles: return "面试字幕"
        case .settings: return "设置"
        }
    }

    var icon: String {
        switch self {
        case .board: return "rectangle.split.3x1"
        case .subtitles: return "captions.bubble"
        case .settings: return "gearshape"
        }
    }
}

/// 主界面：左侧单层侧栏 + 右侧白色页面（标题栏隐藏，内容铺到顶部）
struct RootView: View {
    @Environment(\.modelContext) private var context
    @State private var section: AppSection = .board
    @State private var showingAdd = false
    @State private var sidebarVisible = true

    var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                Sidebar(selection: $section, onAdd: startAdd)
                    .transition(.move(edge: .leading))
            }

            Group {
                switch section {
                case .board: BoardView(onAdd: startAdd)
                case .subtitles: SubtitleControlView { section = .settings }
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.content)
        }
        // 折叠按钮与红绿灯同一行：展开时贴侧栏右上角，收起时跟在红绿灯右侧
        .overlay(alignment: .topLeading) {
            SidebarToggleButton {
                withAnimation(.easeInOut(duration: 0.2)) { sidebarVisible.toggle() }
            }
            .padding(.top, 7)
            .padding(.leading, sidebarVisible ? Sidebar.width - 36 : 80)
        }
        .ignoresSafeArea()
        .sheet(isPresented: $showingAdd) {
            AddApplicationSheet { company, title, url in
                context.insert(JobApplication(company: company, title: title, jobURL: url))
            }
        }
    }

    /// 新增岗位：切到看板并弹出表单
    private func startAdd() {
        section = .board
        showingAdd = true
    }
}

/// 左侧栏：Logo + 新增岗位大按钮 + 模块导航
private struct Sidebar: View {
    static let width: CGFloat = 240

    @Binding var selection: AppSection
    let onAdd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 17, weight: .semibold))
                Text("OfferPilot")
                    .font(.system(size: 20, weight: .bold))
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 16)

            Button(action: onAdd) {
                Label("新增岗位", systemImage: "plus.circle")
            }
            .buttonStyle(SidebarAddButtonStyle())
            .padding(.bottom, 12)

            ForEach(AppSection.allCases) { item in
                NavRow(icon: item.icon, title: item.title, isSelected: selection == item) {
                    selection = item
                }
            }
            Spacer()
        }
        // 顶部留出红绿灯按钮的位置
        .padding(.top, 46)
        .padding(.horizontal, 10)
        .frame(width: Sidebar.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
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
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? Theme.hover : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .keyboardShortcut("s", modifiers: [.control, .command])
        .help("折叠 / 展开侧栏")
    }
}

/// 侧栏导航行：选中灰底，悬停浅灰底
private struct NavRow: View {
    let icon: String
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18)
                Text(title)
            }
            .font(.system(size: 14))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Theme.selected : hovering ? Theme.hover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// 侧栏顶部的通栏白色按钮（对应「新会话」）
private struct SidebarAddButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(configuration.isPressed ? Theme.hover : Theme.content)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )
    }
}
