import AppKit
import Observation
import SwiftUI

/// 置顶悬浮字幕窗：浮在会议窗口上方、不抢焦点、所有桌面和全屏应用里都可见
/// 默认位置在屏幕顶部居中（摄像头正下方），看字幕时视线离镜头近
@MainActor
@Observable
final class SubtitlePanelController {
    static let shared = SubtitlePanelController()

    private(set) var isVisible = false
    /// 字幕窗整体不透明度（0.3~1），持久化到 UserDefaults
    var opacity: Double {
        didSet {
            panel?.alphaValue = opacity
            UserDefaults.standard.set(opacity, forKey: Self.opacityKey)
        }
    }

    @ObservationIgnored private var panel: NSPanel?
    private static let opacityKey = "subtitlePanelOpacity"
    // 改默认尺寸时要换名字，否则会恢复成之前记住的旧尺寸
    private static let frameName = "OfferPilotSubtitlePanel.v2"

    private init() {
        let saved = UserDefaults.standard.double(forKey: Self.opacityKey)
        opacity = saved > 0 ? saved : 0.92
    }

    /// 显示 / 隐藏字幕窗（全局快捷键 ⌃⌥S 调这里）
    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        if panel == nil {
            panel = makePanel()
        }
        panel?.orderFrontRegardless()
        isVisible = true
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
    }

    /// 创建 NSPanel：浮动层级 + 非激活；无标题栏按钮，拖动背景移动，位置大小自动记住
    private func makePanel() -> NSPanel {
        let size = NSSize(width: 680, height: 400)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = NSSize(width: 420, height: 120)
        panel.alphaValue = opacity
        // 共享屏幕时隐藏：仅 macOS 14 对 ScreenCaptureKit 有效，15+ 会被无视；也挡不住镜子/摄像头
        panel.sharingType = .none
        panel.contentView = NSHostingView(rootView: SubtitleOverlayView())

        // 默认：主屏顶部居中，紧贴菜单栏下方；用户拖过就恢复上次的位置
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 8))
        }
        panel.setFrameUsingName(Self.frameName)
        panel.setFrameAutosaveName(Self.frameName)
        return panel
    }
}

/// 字幕排版数据，由各视图上报后合并
private struct SubtitleMetrics: Equatable {
    /// 全部字幕的总高度（不含底部留白）
    var contentHeight: CGFloat = 0
    /// 最后一句的底边在可视区里的位置
    var contentBottom: CGFloat = 0
    /// 最新一句的高度
    var latestHeight: CGFloat = 0
}

private struct SubtitleMetricsKey: PreferenceKey {
    static let defaultValue = SubtitleMetrics()

    static func reduce(value: inout SubtitleMetrics, nextValue: () -> SubtitleMetrics) {
        let next = nextValue()
        if next.contentHeight > 0 {
            value.contentHeight = next.contentHeight
            value.contentBottom = next.contentBottom
        }
        value.latestHeight = max(value.latestHeight, next.latestHeight)
    }
}

/// 自动跟随的记录；只用于判断，不需要触发界面刷新，所以是普通类
private final class FollowState {
    var contentHeight: CGFloat = 0
    var latestID: UUID?
    var firstID: UUID?
    /// 字幕是否已经占满过窗口
    var isFull = false

    func reset() {
        contentHeight = 0
        latestID = nil
        firstID = nil
        isFull = false
    }
}

/// 字幕窗内容：深色半透明面板，每句英文原文 + 中文译文，正在说的英文白色斜体带光标
/// 占满后最新一句保持在窗口中间，下面留白
struct SubtitleOverlayView: View {
    private let session = LiveSubtitleSession.shared
    @State private var follower = FollowState()

    private static let scrollSpace = "subtitleScroll"
    private static let headID = "head"
    private static let tailID = "tail"
    /// 最新一句的顶部停在窗口高度的这个比例，整句大致落在中间
    private static let latestTop = 0.4
    /// 一句话太长、放不下时，让它的底部停在这个比例，下面仍留空白
    private static let longSentenceBottom = 0.7

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            statusBar
            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: 0).id(Self.headID)
                            sentences
                                .background(GeometryReader { geo in
                                    let frame = geo.frame(in: .named(Self.scrollSpace))
                                    Color.clear.preference(
                                        key: SubtitleMetricsKey.self,
                                        value: SubtitleMetrics(contentHeight: frame.height, contentBottom: frame.maxY)
                                    )
                                })
                            // 底部留白：让最后一句也能滚到窗口中间
                            Color.clear.frame(height: 0).id(Self.tailID)
                            Color.clear.frame(height: viewport.size.height)
                        }
                    }
                    .coordinateSpace(name: Self.scrollSpace)
                    .onPreferenceChange(SubtitleMetricsKey.self) { metrics in
                        follow(metrics, viewportHeight: viewport.size.height, proxy: proxy)
                    }
                }
            }
        }
        .padding(.horizontal, 23)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.09, green: 0.10, blue: 0.12).opacity(0.86))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        )
    }

    /// 所有字幕：已定稿的 + 正在说的这句（英文白色斜体 + 光标 + 边说边翻的临时中文）
    private var sentences: some View {
        VStack(alignment: .leading, spacing: 28) {
            if session.latestID == nil {
                Text(session.isRunning ? "等待面试官说话…" : "点「开始字幕」后，面试官的英文会在这里实时翻译成中文")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.55))
            }
            ForEach(session.lines) { line in
                sentence(id: line.id) { LineView(line: line) }
            }
            if !session.partial.isEmpty {
                sentence(id: session.currentID) {
                    VStack(alignment: .leading, spacing: 4) {
                        (Text(session.partial).font(.system(size: 26).italic()).foregroundColor(.white)
                            + Text(" |").font(.system(size: 26, weight: .medium))
                                .foregroundColor(Color(red: 1, green: 0.52, blue: 0.4)))
                        if !session.partialChinese.isEmpty {
                            Text(session.partialChinese)
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 一句字幕的外壳：顶部放滚动锚点，并上报最新一句的高度
    private func sentence<Content: View>(id: UUID, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0).id(id)
            content()
        }
        .background(GeometryReader { geo in
            Color.clear.preference(
                key: SubtitleMetricsKey.self,
                value: SubtitleMetrics(latestHeight: id == session.latestID ? geo.size.height : 0)
            )
        })
    }

    /// 自动跟随：没占满时不滚动；第一次快贴底后，每来一句新的就把它移到窗口中间，下面始终留白
    private func follow(_ metrics: SubtitleMetrics, viewportHeight: CGFloat, proxy: ScrollViewProxy) {
        guard let latestID = session.latestID else {
            // 新的一场：回到顶部，重新从上往下排
            if follower.latestID != nil {
                DispatchQueue.main.async { proxy.scrollTo(Self.headID, anchor: .top) }
            }
            follower.reset()
            return
        }
        // 只有内容变化才处理；内容没变说明是用户自己在滚动，不干预
        guard viewportHeight > 0, metrics.contentHeight != follower.contentHeight else { return }
        follower.contentHeight = metrics.contentHeight

        // 超出行数上限时最早一句被删，内容整体上移，要重新对齐
        let trimmed = follower.firstID != nil && session.lines.first?.id != follower.firstID
        follower.firstID = session.lines.first?.id
        let isNewSentence = latestID != follower.latestID
        follower.latestID = latestID

        let margin = min(40, viewportHeight * 0.1)
        let nearBottom = metrics.contentBottom > viewportHeight - margin
        if nearBottom { follower.isFull = true }
        guard follower.isFull, isNewSentence || trimmed || nearBottom else { return }

        let fitsBelowTop = metrics.latestHeight <= viewportHeight * (1 - Self.latestTop) - margin
        // 等这次布局落定再滚动，否则新加的一句还没有位置
        DispatchQueue.main.async {
            withAnimation(trimmed ? nil : .easeOut(duration: 0.25)) {
                if fitsBelowTop {
                    proxy.scrollTo(latestID, anchor: UnitPoint(x: 0, y: Self.latestTop))
                } else {
                    // 整句放得下就尽量露全，放不下就优先露出最后几行
                    let bottom = max(Self.longSentenceBottom, min(1, metrics.latestHeight / viewportHeight))
                    proxy.scrollTo(Self.tailID, anchor: UnitPoint(x: 0, y: bottom))
                }
            }
        }
    }

    /// 顶部状态条：聆听状态 + 引擎名 + 快捷键提示
    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(session.isRunning ? Color(red: 0.38, green: 0.83, blue: 0.67) : Color.gray)
                .frame(width: 7, height: 7)
            Text(session.isRunning ? "正在聆听 · \(session.engineName)" : "未开始")
            if let error = session.errorMessage {
                Text("· \(error)")
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer()
            Text("⌃⌥S 隐藏")
        }
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.65))
    }
}

/// 一句字幕：英文原文（大、灰）+ 中文译文（加粗、白）
private struct LineView: View {
    let line: SubtitleLine

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(line.english)
                .font(.system(size: 26))
                .foregroundStyle(.white.opacity(0.6))
            if line.translationFailed {
                Text("翻译失败")
                    .font(.system(size: 14))
                    .foregroundStyle(.orange)
            } else if !line.chinese.isEmpty {
                Text(line.chinese)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white)
            } else if ConfigStore.shared.hasDeepSeek {
                Text("翻译中…")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.4))
            }
        }
        .textSelection(.enabled)
    }
}
