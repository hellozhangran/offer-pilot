import AppKit
import Observation
import SwiftUI

/// 记录时悬浮在会议上方的小浮条：只有一行，让用户知道正在正常记录
/// 不抢键盘焦点，可拖动，可收起成只剩红点和时长
@MainActor
@Observable
final class InterviewStripController {
    static let shared = InterviewStripController()

    enum Content: Equatable {
        case live
        /// 结束后的提示；record 为 nil 表示没识别到对话
        case finished(UUID?)
    }

    private(set) var content = Content.live
    private(set) var isCollapsed = false

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var dismissal: Task<Void, Never>?
    /// 浮条顶边中点；收起、展开、换内容时都以它为准，位置不跳
    @ObservationIgnored private var anchor: NSPoint?

    private static let anchorKey = "interviewStripAnchor"
    static let height: CGFloat = 36

    /// 开始记录时显示
    func show() {
        dismissal?.cancel()
        content = .live
        isCollapsed = false
        if panel == nil { panel = makePanel() }
        anchor = savedAnchor ?? defaultAnchor
        layout()
        panel?.orderFrontRegardless()
    }

    /// 记录结束：显示「去复盘」，5 秒后自己消失
    func finish(_ record: InterviewRecord?) {
        guard let record, panel != nil else { return hide() }
        content = .finished(record.lines.isEmpty ? nil : record.id)
        isCollapsed = false
        layout()
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() {
        dismissal?.cancel()
        panel?.orderOut(nil)
    }

    func setCollapsed(_ collapsed: Bool) {
        guard content == .live, isCollapsed != collapsed else { return }
        isCollapsed = collapsed
        layout()
    }

    /// 点「去复盘」
    func review(_ id: UUID) {
        hide()
        AppRouter.shared.open(.review(id))
    }

    /// 拖动结束，记住新位置
    func didMove() {
        guard let frame = panel?.frame else { return }
        anchor = NSPoint(x: frame.midX, y: frame.maxY)
        UserDefaults.standard.set([frame.midX, frame.maxY], forKey: Self.anchorKey)
        layout()
    }

    /// 时长变成 h:mm:ss 后，收起的浮条要加宽
    func layout() {
        guard let panel, let anchor else { return }
        let isLong = InterviewSession.shared.elapsed >= 3600
        let width: CGFloat = switch content {
        case .live: isCollapsed ? (isLong ? 104 : 86) : 468
        case .finished: 208
        }
        var frame = NSRect(x: anchor.x - width / 2, y: anchor.y - Self.height, width: width, height: Self.height)
        // 靠边展开时推回屏幕里
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchor.x, y: anchor.y - 1)) } ?? NSScreen.main
        if let visible = screen?.frame {
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - Self.height)
        }
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// 上次拖到的位置；那块屏幕已经拔掉就不用它
    private var savedAnchor: NSPoint? {
        guard let saved = UserDefaults.standard.array(forKey: Self.anchorKey) as? [Double], saved.count == 2 else { return nil }
        let point = NSPoint(x: saved[0], y: saved[1])
        return NSScreen.screens.contains { $0.frame.contains(NSPoint(x: point.x, y: point.y - 1)) } ? point : nil
    }

    /// 默认在主屏顶部正中，靠近摄像头，看它时视线不会明显离开镜头
    private var defaultAnchor: NSPoint {
        let visible = NSScreen.main?.visibleFrame ?? .zero
        return NSPoint(x: visible.midX, y: visible.maxY - 10)
    }

    private func makePanel() -> NSPanel {
        // 无边框窗口默认不会成为键盘焦点，点它也不影响用户在会议里打字
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 468, height: Self.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // 和字幕窗一样尽量不进共享画面；macOS 15 起系统不再保证
        panel.sharingType = .none
        panel.contentView = NSHostingView(rootView: InterviewStripView())
        return panel
    }
}

/// 浮条内容
struct InterviewStripView: View {
    private let session = InterviewSession.shared
    private let strip = InterviewStripController.shared
    private let capture = AudioCaptureService.shared

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(isFaulty ? Theme.warningFill : Theme.stripFill))
            // 描边盖在最上层，不关掉点击会把下面的按钮和拖动全挡住
            .overlay(Capsule().strokeBorder(isFaulty ? Theme.warningEdge : Theme.stripEdge, lineWidth: 1).allowsHitTesting(false))
            // 收起时出了新问题要让用户看见
            .onChange(of: session.fault) { if session.fault != nil { strip.setCollapsed(false) } }
            .onChange(of: session.elapsed >= 3600) { strip.layout() }
    }

    /// 只有正常显示问题时整条变黄；确认结束时仍用普通颜色
    private var isFaulty: Bool { strip.content == .live && session.fault != nil && !session.isConfirmingEnd }

    @ViewBuilder private var content: some View {
        if case .finished(let id) = strip.content {
            finished(id)
        } else if strip.isCollapsed {
            clock.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StripHitArea(onClick: { strip.setCollapsed(false) }, onMove: { strip.didMove() }))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("展开面试记录浮条")
        } else {
            HStack(spacing: 0) {
                clock.padding(.leading, 15)
                (isFaulty ? Theme.warningEdge : Theme.edge).frame(width: 1, height: 16).padding(.leading, 12)
                if session.isConfirmingEnd { confirmation } else { live }
            }
            .frame(maxHeight: .infinity)
            .background(StripHitArea(onMove: { strip.didMove() }))
        }
    }

    /// 红点 + 时长
    private var clock: some View {
        HStack(spacing: 8) {
            Circle().fill(Theme.recording).frame(width: 8, height: 8)
            Text(session.elapsed.clockText)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(isFaulty ? Theme.warningText : Theme.text)
                .fixedSize()
        }
        .allowsHitTesting(false)
    }

    /// 正常记录：谁在说、说了什么；有问题时换成原因
    @ViewBuilder private var live: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
            HStack(spacing: 0) {
                if session.phase == .finishing {
                    Text("正在整理文稿…").foregroundStyle(Theme.secondary)
                } else if let fault = session.fault {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 13, weight: .medium)).padding(.trailing, 10)
                    Text(fault).fontWeight(.medium)
                } else if let speech = session.speech, timeline.date.timeIntervalSince(speech.at) < 3 {
                    let isMe = speech.speaker == .me, color = isMe ? Theme.green : Theme.blue
                    VoiceBars(level: isMe ? capture.micLevel : capture.meetingLevel, color: color).padding(.trailing, 10)
                    Text(speech.speaker.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(color).padding(.trailing, 10)
                    GeometryReader { geo in
                        Text(Self.tail(of: speech.text, fitting: geo.size.width))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                    }
                } else {
                    VoiceBars(level: 0, color: Theme.muted).padding(.trailing, 10)
                    Text("正在记录，等待发言").foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .foregroundStyle(isFaulty ? Theme.warningText : Theme.text)
        }
        .padding(.leading, 13)
        .allowsHitTesting(false)
        if session.isRunning {
            control("chevron.up", label: "收起") { strip.setCollapsed(true) }
            (isFaulty ? Theme.warningEdge : Theme.edge).frame(width: 1, height: 16)
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(isFaulty ? Theme.warningText : Theme.recording)
                .frame(width: 10, height: 10)
                .frame(width: 34, height: 30)
                .overlay(StripHitArea(onClick: { session.requestEnd() }))
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("停止记录")
                .padding(.trailing, 7)
        }
    }

    private func control(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Image(systemName: icon)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(isFaulty ? Theme.warningText : Theme.secondary)
            .frame(width: 30, height: 30)
            .overlay(StripHitArea(onClick: action))
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
    }

    /// 「继续」正好压在原来停止键的位置，手快连点两下也不会误停
    @ViewBuilder private var confirmation: some View {
        Text("结束记录？").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            .padding(.leading, 17)
            .allowsHitTesting(false)
        Spacer(minLength: 0)
        Text("结束").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.red)
            .frame(width: 52, height: 30)
            .overlay(StripHitArea(onClick: { Task { await session.end() } }))
            .accessibilityAddTraits(.isButton)
            .padding(.trailing, 10)
        Text("继续").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.onBlack)
            .frame(width: 64, height: 26)
            .background(Capsule().fill(Theme.black))
            .overlay(StripHitArea(onClick: { session.cancelEnd() }))
            .accessibilityAddTraits(.isButton)
            .padding(.trailing, 8)
    }

    private func finished(_ id: UUID?) -> some View {
        HStack(spacing: 8) {
            if let id {
                Image(systemName: "checkmark.circle").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.green)
                Text("文稿已生成").foregroundStyle(Theme.text)
                Text("·").foregroundStyle(Theme.muted)
                HStack(spacing: 8) {
                    Text("去复盘").fontWeight(.semibold)
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(Theme.green)
                .frame(height: 30)
                .overlay(StripHitArea(onClick: { strip.review(id) }))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            } else {
                Image(systemName: "info.circle").foregroundStyle(Theme.muted)
                Text("没有识别到对话").foregroundStyle(Theme.secondary)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .fixedSize()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 放不下时从开头按整词去掉，保证总能看到刚说的那几个词
    static func tail(of text: String, fitting width: CGFloat) -> String {
        let font = NSFont.systemFont(ofSize: 13)
        func fits(_ string: String) -> Bool { (string as NSString).size(withAttributes: [.font: font]).width <= width }
        if fits(text) { return text }
        var words = text.suffix(200).split(separator: " ").map(String.init)
        while words.count > 1 {
            words.removeFirst()
            let candidate = "… " + words.joined(separator: " ")
            if fits(candidate) { return candidate }
        }
        // 只剩一个超长的词，按字去掉
        var rest = words.first ?? text
        while !rest.isEmpty, !fits("… " + rest) { rest.removeFirst() }
        return "… " + rest
    }
}

/// 5 根跟着音量跳动的竖线
private struct VoiceBars: View {
    let level: Float
    let color: Color
    private static let shape: [CGFloat] = [0.4, 0.75, 1, 0.65, 0.4]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.shape.indices, id: \.self) { index in
                Capsule().fill(color).frame(width: 2, height: max(2, 17 * Self.shape[index] * CGFloat(level).squareRoot()))
            }
        }
        .frame(width: 18, height: 18)
        .animation(.easeOut(duration: 0.1), value: level)
    }
}

/// 浮条上的点击和拖动。SwiftUI 的按钮在非活动窗口里第一下点击会被吃掉，也没法同时支持拖动窗口，所以用 AppKit 处理
private struct StripHitArea: NSViewRepresentable {
    var onClick: () -> Void = {}
    /// 有值时可以拖动整个浮条
    var onMove: (() -> Void)?

    func makeNSView(context: Context) -> HitView { HitView() }

    func updateNSView(_ view: HitView, context: Context) {
        view.onClick = onClick
        view.onMove = onMove
        view.isEnabled = context.environment.isEnabled
    }

    final class HitView: NSView {
        var onClick: () -> Void = {}
        var onMove: (() -> Void)?
        var isEnabled = true

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// 移动超过 3 点算拖动，否则松手时算点击
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let mouse = NSEvent.mouseLocation, origin = window.frame.origin
            var isDragging = false
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let now = NSEvent.mouseLocation, dx = now.x - mouse.x, dy = now.y - mouse.y
                if next.type == .leftMouseUp { break }
                if hypot(dx, dy) > 3 { isDragging = true }
                if isDragging, onMove != nil { window.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy)) }
            }
            if isDragging { onMove?() } else if isEnabled { onClick() }
        }
    }
}
