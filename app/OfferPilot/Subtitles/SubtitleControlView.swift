import SwiftUI

/// 面试字幕页：开始/停止实时字幕、看两路电平、调字幕窗、看引擎状态
struct SubtitleControlView: View {
    let onOpenSettings: () -> Void
    private let session = LiveSubtitleSession.shared
    private let capture = AudioCaptureService.shared
    private let panel = SubtitlePanelController.shared
    private let config = ConfigStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.bottom, 22)
                heroCard.padding(.bottom, 22)
                section("音频输入") { audioRows }.padding(.bottom, 22)
                section("字幕窗") { panelRows }.padding(.bottom, 22)
                engineSection
                if let alert {
                    AlertBanner(message: alert).padding(.top, 10)
                }
            }
            .frame(maxWidth: 768)
            .padding(.top, 52)
            .padding(.horizontal, 32)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }

    /// 需要用户处理的问题：先报运行错误，再提示没配翻译
    private var alert: String? {
        if let error = session.errorMessage ?? capture.errorMessage { return error }
        return config.hasDeepSeek ? nil : "当前仅显示英文。请在设置中填写 DeepSeek Key 以启用中文翻译。"
    }

    private var header: some View {
        HStack {
            Text("面试字幕")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Theme.text)
            Spacer()
            if capture.sessionFolder != nil {
                Button(action: capture.revealSessionFolder) {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                        Text("打开录音与逐字稿")
                        Image(systemName: "arrow.up.right").font(.system(size: 11))
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 36)
    }

    /// 顶部状态条：最醒目的开始 / 停止；进行中变成深色
    private var heroCard: some View {
        let live = session.isRunning
        let mint = Color(red: 0.38, green: 0.83, blue: 0.67)
        return HStack(spacing: 18) {
            Image(systemName: "waveform")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(live ? mint : Theme.text)
                .frame(width: 56, height: 56)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(live ? Color.white.opacity(0.12) : Theme.card)
                )
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 9) {
                    Text(live ? "正在聆听" : session.isStarting ? "正在启动" : "字幕未开始")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(live ? .white : Theme.text)
                    if live { Circle().fill(mint).frame(width: 8, height: 8) }
                }
                Text(live ? "英语 → 简体中文   ·   正在录音" : "开始后将录制会议声音和麦克风。")
                    .font(.system(size: 13))
                    .foregroundStyle(live ? .white.opacity(0.7) : Theme.secondary)
            }
            Spacer()
            Button(action: toggleSession) {
                HStack(spacing: 8) {
                    Image(systemName: live ? "stop.fill" : "play.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(live ? Color(red: 0.89, green: 0.29, blue: 0.18) : Theme.onBlack)
                    Text(live ? "停止字幕" : session.isStarting ? "启动中…" : "开始字幕")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(live ? Color(white: 0.12) : Theme.onBlack)
                }
                .frame(width: 136, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(live ? Color.white : Theme.black)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.isStarting)
        }
        .padding(.horizontal, 28)
        .frame(height: 116)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(live ? Theme.live : Theme.group))
        .overlay {
            if live {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            }
        }
    }

    /// 小标题 + 浅灰分组
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.text)
                .frame(height: 24)
            VStack(spacing: 0, content: content)
                .padding(.horizontal, 22)
                .padding(.vertical, 3)
                .groupSurface()
        }
    }

    @ViewBuilder private var audioRows: some View {
        LevelRow(title: "会议声音", icon: "speaker.wave.2", level: capture.meetingLevel, isRunning: capture.isRunning)
        Theme.line.frame(height: 1)
        LevelRow(title: "麦克风", icon: "mic", level: capture.micLevel, isRunning: capture.isRunning)
    }

    @ViewBuilder private var panelRows: some View {
        HStack(spacing: 4) {
            Text("显示字幕窗")
                .font(.system(size: 14))
                .foregroundStyle(Theme.text)
                .padding(.trailing, 8)
            ForEach(["⌃", "⌥", "S"], id: \.self) { key in
                Text(key)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.edge, lineWidth: 1))
            }
            Spacer()
            Toggle("显示字幕窗", isOn: Binding(
                get: { panel.isVisible },
                set: { $0 ? panel.show() : panel.hide() }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(Theme.green)
        }
        .frame(height: 50)
        Theme.line.frame(height: 1)
        HStack(spacing: 0) {
            Text("不透明度")
                .font(.system(size: 14))
                .foregroundStyle(Theme.text)
                .frame(width: 170, alignment: .leading)
            Slider(value: Binding(get: { panel.opacity }, set: { panel.opacity = $0 }), in: 0.3...1)
                .tint(Theme.black)
            Text("\(Int((panel.opacity * 100).rounded()))%")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.secondary)
                .frame(width: 98, alignment: .trailing)
        }
        .frame(height: 50)
    }

    /// 识别 / 翻译引擎状态
    private var engineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("识别与翻译").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Button(action: onOpenSettings) {
                    HStack(spacing: 5) {
                        Text("去设置")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium))
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(height: 24)
            HStack(spacing: 28) {
                engine("语音识别", value: config.hasDeepgram ? "Deepgram" : "Apple 本地识别", ready: true)
                Theme.edge.frame(width: 1, height: 24)
                engine(
                    "字幕翻译",
                    value: config.hasDeepSeek ? "DeepSeek · \(config.config.deepseekModel)" : "未配置 DeepSeek Key",
                    ready: config.hasDeepSeek
                )
            }
            .padding(.horizontal, 22)
            .frame(height: 68)
            .groupSurface()
        }
    }

    private func engine(_ title: String, value: String, ready: Bool) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13)).foregroundStyle(Theme.secondary)
            Circle().fill(ready ? Theme.green : Theme.orange).frame(width: 7, height: 7)
            Text(value)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(ready ? Theme.text : Theme.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

/// 一路音频：图标 + 名称 + 分段电平 + 状态
private struct LevelRow: View {
    let title: String
    let icon: String
    let level: Float
    let isRunning: Bool

    private static let segments = 36

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 19)
                Text(title).font(.system(size: 14)).foregroundStyle(Theme.text)
            }
            .frame(width: 170, alignment: .leading)
            HStack(spacing: 3) {
                ForEach(0..<Self.segments, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(index < Int((level * Float(Self.segments)).rounded(.up)) ? Theme.green : Theme.track)
                        .frame(maxWidth: .infinity)
                        .frame(height: 10)
                }
            }
            Text(isRunning ? "录制中" : "未启动")
                .font(.system(size: 13))
                .foregroundStyle(isRunning ? Theme.green : Theme.muted)
                .frame(width: 98, alignment: .trailing)
        }
        .frame(height: 50)
    }
}
