import SwiftUI

/// 面试字幕页：开始/停止实时字幕、看两路电平、调字幕窗透明度、打开录音和逐字稿
struct SubtitleControlView: View {
    let onOpenSettings: () -> Void
    private let session = LiveSubtitleSession.shared
    private let capture = AudioCaptureService.shared
    private let panel = SubtitlePanelController.shared
    private let config = ConfigStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(
                    title: "面试字幕",
                    subtitle: "全局快捷键 ⌃⌥S 显示 / 隐藏字幕窗",
                    actionTitle: session.isRunning ? "停止字幕" : (session.isStarting ? "启动中…" : "开始字幕"),
                    actionIcon: session.isRunning ? "stop.fill" : "play.fill",
                    action: toggleSession
                )

                engineCard
                captureCard
                panelCard
            }
            .padding(.top, 56)
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
    }

    /// 识别 / 翻译引擎状态
    private var engineCard: some View {
        Card(title: "引擎") {
            InfoRow(
                title: "语音识别",
                value: config.hasDeepgram ? "Deepgram 云端流式" : "Apple 本地识别（未配置 Deepgram，准确率一般）"
            )
            InfoRow(
                title: "翻译",
                value: config.hasDeepSeek ? "DeepSeek · \(config.config.deepseekModel)" : "未配置 DeepSeek Key，只显示英文"
            )
            Button("去设置", action: onOpenSettings)
                .buttonStyle(OutlineButtonStyle())
            if let error = session.errorMessage ?? capture.errorMessage {
                Text(error).font(.system(size: 12)).foregroundStyle(.red)
            }
        }
    }

    /// 两路电平 + 录音文件夹
    private var captureCard: some View {
        Card(title: "音频") {
            LevelRow(title: "会议声音", icon: "speaker.wave.2", level: capture.meetingLevel)
            LevelRow(title: "麦克风", icon: "mic", level: capture.micLevel)
            if capture.sessionFolder != nil {
                Button("打开录音与逐字稿", action: capture.revealSessionFolder)
                    .buttonStyle(OutlineButtonStyle())
            }
            Text("会议声音抓的是本机所有 App 的播放声音（Zoom / Meet / Teams / 浏览器都行），同时录下会议声音、你的麦克风和中英逐字稿。首次开始会依次弹出 语音识别、麦克风、系统录音 三个授权。会议声音电平一直不动，请到 系统设置 › 隐私与安全性 › 录屏与系统录音 里打开 OfferPilot。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 字幕窗显示开关与透明度
    private var panelCard: some View {
        Card(title: "字幕窗") {
            HStack(spacing: 10) {
                Text("不透明度").font(.system(size: 13)).frame(width: 96, alignment: .leading)
                Slider(value: Binding(get: { panel.opacity }, set: { panel.opacity = $0 }), in: 0.3...1)
                Text("\(Int(panel.opacity * 100))%")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            }
            Button(panel.isVisible ? "隐藏字幕窗" : "显示字幕窗", action: panel.toggle)
                .buttonStyle(OutlineButtonStyle())
            Text("字幕窗默认在屏幕顶部居中（摄像头下方），可拖动、可拉伸，位置会记住。共享屏幕时尽量只共享会议窗口而不是整个屏幕。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 开始 / 停止实时字幕
    private func toggleSession() {
        if session.isRunning {
            session.stop()
        } else {
            Task { await session.start() }
        }
    }
}

/// 浅灰底卡片容器
struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 15, weight: .semibold))
            content
        }
        .padding(20)
        .frame(maxWidth: 620, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.column))
    }
}

/// 左标题右数值的一行
private struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 13)).frame(width: 96, alignment: .leading)
            Text(value).font(.system(size: 13)).foregroundStyle(.secondary)
        }
    }
}

/// 一路音频的电平条
private struct LevelRow: View {
    let title: String
    let icon: String
    let level: Float

    var body: some View {
        HStack(spacing: 10) {
            Label(title, systemImage: icon)
                .font(.system(size: 13))
                .frame(width: 96, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.border)
                    Capsule()
                        .fill(Color.green)
                        .frame(width: geo.size.width * CGFloat(level))
                        .animation(.linear(duration: 0.08), value: level)
                }
            }
            .frame(height: 6)
        }
    }
}
