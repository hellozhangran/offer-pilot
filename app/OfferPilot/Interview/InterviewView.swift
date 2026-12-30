import SwiftUI
import SwiftData

/// 面试页：上面开始或结束记录，下面是以往的面试
struct InterviewView: View {
    let onOpen: (InterviewRecord) -> Void

    private let session = InterviewSession.shared
    private let store = InterviewStore.shared
    private let config = ConfigStore.shared
    private let panel = SubtitlePanelController.shared
    @Query private var conversations: [Conversation]
    @State private var deleting: InterviewRecord?
    @State private var deleteError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("面试").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text).frame(height: 36)
                VStack(spacing: 0) {
                    if session.phase == .running || session.phase == .finishing { LiveSection() } else { setup }
                }
                .padding(20)
                .frame(height: 210)
                .groupSurface(radius: 18)
                .padding(.top, 23)
                if let alert { AlertBanner(message: alert).padding(.top, 12) }
                // 字幕窗的开关和不透明度只在用实时字幕时有意义
                if session.mode == .subtitles { panelRows.padding(.top, 12) }
                Text("面试记录").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 34)
                if store.records.isEmpty { emptyList.padding(.top, 20) } else { list.padding(.top, 14) }
            }
            .frame(maxWidth: 768)
            .padding(.top, 49)
            .padding(.horizontal, 32)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog(
            "删除「\(deleting?.title ?? "")」？",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
        ) { record in
            Button("删除", role: .destructive) { delete(record) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("录音和文稿会移到废纸篓，复盘对话会保留。")
        }
    }

    /// 需要用户处理的问题
    private var alert: String? {
        if let error = deleteError ?? session.errorMessage { return error }
        if session.mode == .subtitles {
            if let error = LiveSubtitleSession.shared.errorMessage { return error }
            if !config.hasDeepSeek { return "当前只显示英文。请在设置里填写 DeepSeek Key 以启用中文翻译。" }
        }
        return nil
    }

    // MARK: - 开始前

    @ViewBuilder private var setup: some View {
        HStack(spacing: 12) {
            ModeCard(icon: "waveform", title: "只记录", detail: "记录双方对话，只显示小浮条", isSelected: session.mode == .record) {
                session.mode = .record
            }
            ModeCard(icon: "captions.bubble", title: "实时字幕", detail: "打开字幕窗，实时显示中文翻译", isSelected: session.mode == .subtitles) {
                session.mode = .subtitles
            }
        }
        Spacer(minLength: 0)
        HStack {
            JobMenu(selection: session.job, placeholder: "关联岗位（可选）", weight: .regular) { session.job = $0 }
            Spacer()
            Button { Task { await session.start() } } label: {
                HStack(spacing: 11) {
                    Image(systemName: "play.fill").font(.system(size: 11))
                    Text(session.phase == .starting ? "启动中…" : session.mode == .record ? "开始记录" : "开始字幕")
                }
                .font(.system(size: 15, weight: .medium))
                .frame(width: 148)
            }
            .buttonStyle(PrimaryButtonStyle(height: 44, horizontalPadding: 0))
        }
        .disabled(session.phase == .starting)
    }

    /// 字幕窗开关和不透明度
    private var panelRows: some View {
        HStack(spacing: 12) {
            Toggle("显示字幕窗", isOn: Binding(get: { panel.isVisible }, set: { $0 ? panel.show() : panel.hide() }))
                .toggleStyle(.switch)
                .tint(Theme.green)
                .controlSize(.small)
            Text("⌃⌥S").font(.system(size: 12)).foregroundStyle(Theme.muted)
            Spacer()
            Text("不透明度")
            Slider(value: Binding(get: { panel.opacity }, set: { panel.opacity = $0 }), in: 0.3...1).tint(Theme.black).frame(width: 180)
            Text("\(Int((panel.opacity * 100).rounded()))%")
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(Theme.secondary)
                .frame(width: 40, alignment: .trailing)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 20)
        .frame(height: 48)
        .groupSurface()
    }

    // MARK: - 记录列表

    private var emptyList: some View {
        VStack(spacing: 0) {
            Image(systemName: "doc.text").font(.system(size: 28)).foregroundStyle(Theme.muted)
            Text("还没有面试记录").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 18)
            Text("面试结束后，可以在这里回听对话、查看文稿和复盘。")
                .font(.system(size: 14)).foregroundStyle(Theme.secondary).padding(.top, 12)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 250)
        .groupSurface(radius: 16)
    }

    private var list: some View {
        VStack(spacing: 0) {
            RecordColumns(name: Text("公司与岗位"), date: "面试日期", duration: "时长", status: Text("复盘"))
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .frame(height: 38)
            Theme.line.frame(height: 1)
            ForEach(Array(store.records.enumerated()), id: \.element.id) { index, record in
                if index > 0 { Theme.line.frame(height: 1).padding(.horizontal, 12) }
                RecordRow(record: record, isReviewed: isReviewed(record)) { onOpen(record) }
                    .contextMenu {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([InterviewStore.folder(of: record)]) }
                        Button("删除", role: .destructive) { deleting = record }
                    }
            }
        }
    }

    /// 复盘的回复出来了才算；对话被删或还没答完都算待复盘
    private func isReviewed(_ record: InterviewRecord) -> Bool {
        conversations.first { $0.id == record.reviewID }?.messages.contains { !$0.isUser && $0.errorText == nil } ?? false
    }

    private func delete(_ record: InterviewRecord) {
        if InterviewPlayer.shared.recordID == record.id { InterviewPlayer.shared.stop() }
        do {
            try store.delete(record.id)
            deleteError = nil
        } catch {
            deleteError = "删除失败：\(error.localizedDescription)"
        }
    }
}

/// 记录方式的选项卡
private struct ModeCard: View {
    let icon: String
    let title: String
    let detail: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 20) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 26)
                VStack(alignment: .leading, spacing: 9) {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(detail).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
                ZStack {
                    Circle().strokeBorder(isSelected ? Theme.text : Theme.edge, lineWidth: isSelected ? 5 : 1).frame(width: 16, height: 16)
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
            .frame(height: 90)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(isSelected ? Theme.text : Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 选看板上的岗位；也可以不关联
struct JobMenu: View {
    let selection: JobReference?
    let placeholder: String
    var weight = Font.Weight.medium
    let onSelect: (JobReference?) -> Void
    @Query(sort: \JobApplication.updatedAt, order: .reverse) private var jobs: [JobApplication]

    var body: some View {
        Menu {
            ForEach(jobs) { job in
                let reference = JobReference(job)
                Button { onSelect(reference) } label: {
                    if job.id == selection?.id { Label(reference.text, systemImage: "checkmark") } else { Text(reference.text) }
                }
            }
            if jobs.isEmpty { Text("看板上还没有岗位") }
            if selection != nil {
                Divider()
                Button("不关联岗位") { onSelect(nil) }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "briefcase").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                Text(selection?.text ?? placeholder)
                    .font(.system(size: 14, weight: selection == nil ? .regular : weight))
                    .foregroundStyle(selection == nil ? Theme.secondary : Theme.text)
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.secondary)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// 记录中：时长、两路音量、结束
private struct LiveSection: View {
    private let session = InterviewSession.shared
    private let capture = AudioCaptureService.shared

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Circle().fill(Theme.recording).frame(width: 10, height: 10)
                    Text(session.phase == .finishing ? "正在整理文稿" : "正在记录").font(.system(size: 16, weight: .semibold))
                }
                Text(session.elapsed.clockText).font(.system(size: 32, weight: .medium, design: .monospaced))
            }
            .foregroundStyle(Theme.text)
            .padding(.leading, 4)
            .frame(width: 167, alignment: .leading)
            Theme.edge.frame(width: 1, height: 78)
            VStack(alignment: .leading, spacing: 18) {
                LevelHistory(icon: "speaker.wave.2", title: "会议声音", color: Theme.blue) { capture.meetingLevel }
                LevelHistory(icon: "mic", title: "麦克风", color: Theme.green) { capture.micLevel }
            }
            .padding(.leading, 32)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 90)
        Spacer(minLength: 0)
        HStack {
            if session.isConfirmingEnd {
                Text("结束记录？").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).padding(.leading, 4)
            } else if let fault = session.fault {
                Label(fault, systemImage: "exclamationmark.triangle").font(.system(size: 14)).foregroundStyle(Theme.orange)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "briefcase").font(.system(size: 13))
                    Text(session.job?.text ?? "未关联岗位").font(.system(size: 14)).lineLimit(1)
                }
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 4)
            }
            Spacer()
            // 和浮条一样先确认；「继续」压在原来的位置上，防止连点误停
            if session.isConfirmingEnd {
                Button { Task { await session.end() } } label: {
                    Text("结束").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.red)
                        .frame(width: 72, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { session.cancelEnd() } label: { Text("继续").font(.system(size: 15, weight: .medium)).frame(width: 148) }
                    .buttonStyle(PrimaryButtonStyle(height: 44, horizontalPadding: 0))
            } else {
                Button { session.requestEnd() } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "stop.fill").font(.system(size: 11))
                        Text(session.mode == .record ? "结束记录" : "停止字幕")
                    }
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 148)
                }
                .buttonStyle(PrimaryButtonStyle(height: 44, horizontalPadding: 0))
                .disabled(session.phase != .running)
            }
        }
    }
}

/// 一路声音最近几秒的音量；没声音时是一排灰点
private struct LevelHistory: View {
    let icon: String
    let title: String
    let color: Color
    let level: () -> Float

    private static let count = 33
    @State private var history = [Float](repeating: 0, count: count)

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Theme.secondary).frame(width: 17)
                Text(title).font(.system(size: 14)).foregroundStyle(Theme.secondary)
            }
            .frame(width: 120, alignment: .leading)
            HStack(spacing: 6) {
                ForEach(history.indices, id: \.self) { index in
                    let value = CGFloat(history[index])
                    Capsule().fill(value > 0.02 ? color : Theme.track).frame(width: 6, height: 3 + 17 * value)
                }
            }
        }
        .frame(height: 20)
        .task {
            while !Task.isCancelled {
                history = history.dropFirst() + [level()]
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

/// 列表的四列，表头和每行共用，保证对齐
private struct RecordColumns<Name: View, Status: View>: View {
    let name: Name
    let date: String
    let duration: String
    let status: Status

    var body: some View {
        HStack(spacing: 0) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            Text(date).frame(width: 148, alignment: .leading)
            Text(duration).monospacedDigit().frame(width: 116, alignment: .leading)
            status.frame(width: 120, alignment: .leading)
            Color.clear.frame(width: 21, height: 1)
        }
        .padding(.horizontal, 12)
    }
}

private struct RecordRow: View {
    let record: InterviewRecord
    let isReviewed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            RecordColumns(name: name, date: record.dayText, duration: record.duration.clockText, status: status)
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondary)
                .frame(height: 76)
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted).padding(.trailing, 16)
                }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? Theme.group : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var name: some View {
        HStack(spacing: 13) {
            if let job = record.job {
                CompanyAvatar(company: job.company, size: 34, radius: 10)
            } else {
                Image(systemName: "waveform").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.side))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(record.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Text(record.job.map { $0.title.isEmpty ? "岗位名待补充" : $0.title } ?? "未关联岗位").font(.system(size: 13))
            }
            .lineLimit(1)
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            if isReviewed {
                Image(systemName: "checkmark.circle").font(.system(size: 12, weight: .medium)).frame(width: 14)
                Text("已复盘")
            } else {
                Circle().frame(width: 6, height: 6).frame(width: 14)
                Text("待复盘")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(isReviewed ? Theme.green : Theme.secondary)
    }
}
