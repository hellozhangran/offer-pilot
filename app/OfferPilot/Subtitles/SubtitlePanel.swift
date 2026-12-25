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

/// 字幕窗内容：深色半透明面板，每句英文原文 + 中文译文，最新的在最下面，正在说的英文灰色斜体
struct SubtitleOverlayView: View {
    private let session = LiveSubtitleSession.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            statusBar
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        if session.lines.isEmpty && session.partial.isEmpty {
                            Text(session.isRunning ? "等待面试官说话…" : "点「开始字幕」后，面试官的英文会在这里实时翻译成中文")
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        ForEach(session.lines) { line in
                            LineView(line: line)
                        }
                        // 正在说的这句：英文灰色斜体 + 边说边翻的临时中文
                        if !session.partial.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.partial)
                                    .font(.system(size: 26).italic())
                                    .foregroundStyle(.white.opacity(0.5))
                                if !session.partialChinese.isEmpty {
                                    Text(session.partialChinese)
                                        .font(.system(size: 19, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.85))
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // 有新内容就滚到最底
                .onChange(of: session.lines.count) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: session.partial) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: session.partialChinese) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: session.lines.last?.chinese) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.78))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        )
    }

    /// 顶部状态条：聆听状态 + 引擎名 + 快捷键提示
    private var statusBar: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(session.isRunning ? Color.green : Color.gray)
                .frame(width: 6, height: 6)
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
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.5))
    }
}

/// 一句字幕：英文原文（大、灰）+ 中文译文（加粗、白）
private struct LineView: View {
    let line: SubtitleLine

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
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
