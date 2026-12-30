import SwiftUI
import SwiftData

/// 文稿页：逐句看、回听、改正，然后去复盘
struct TranscriptView: View {
    let record: InterviewRecord
    let onBack: () -> Void
    let onReview: () -> Void

    private let store = InterviewStore.shared
    private let player = InterviewPlayer.shared
    @State private var editing: UUID?
    @State private var draft = ""
    @State private var playbackFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Theme.line.frame(height: 1).padding(.top, 18)
            if record.lines.isEmpty {
                Text("这场面试没有识别到对话。").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Text(playbackFailed ? "录音打不开，文件可能已被移走或没有录完整。" : "点击句子回听")
                    Spacer()
                    if record.lines.contains(where: { !$0.unsure.isEmpty }) {
                        HStack(spacing: 8) {
                            Text("_").foregroundStyle(Theme.unsureText).frame(width: 12, height: 14).background(Theme.unsureFill)
                            Text("识别待确认")
                        }
                    }
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .frame(height: 48)
                lines
            }
            playback.padding(.top, 12).padding(.bottom, 32)
        }
        .frame(maxWidth: 768)
        .padding(.top, 26)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { player.stop() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onBack) {
                HStack(spacing: 9) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .medium))
                    Text("面试").font(.system(size: 14))
                }
                .foregroundStyle(Theme.secondary)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack(alignment: .center) {
                Text("面试文稿").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Button(action: onReview) {
                    HStack(spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 13))
                        Text("复盘").font(.system(size: 15, weight: .medium))
                    }
                    .frame(width: 112)
                }
                .buttonStyle(PrimaryButtonStyle(height: 42, horizontalPadding: 0))
                .disabled(record.lines.isEmpty || editing != nil)
            }
            .padding(.top, 12)
            HStack(spacing: 16) {
                JobMenu(selection: record.job, placeholder: "关联岗位") { job in store.update(record.id) { $0.job = job } }
                Theme.edge.frame(width: 1, height: 14)
                Text("\(record.dayText)   ·   \(record.duration.clockText)")
                    .font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.top, 14)
        }
    }

    private var lines: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 4) {
                    ForEach(record.lines) { line in
                        if editing == line.id {
                            editor(line)
                        } else {
                            TranscriptRow(
                                line: line, isCurrent: line.id == currentID, isPlaying: player.isPlaying && line.id == currentID,
                                onPlay: { toggle(line) }, onEdit: { edit(line) }
                            )
                        }
                    }
                }
            }
            // 回听时跟着滚动；正在改字时不动，免得输入框跑掉
            .onChange(of: currentID) {
                if player.isPlaying, editing == nil, let currentID { withAnimation { proxy.scrollTo(currentID, anchor: .center) } }
            }
        }
    }

    /// 正在回听的那句：最后一句已经开始的
    private var currentID: UUID? {
        guard player.recordID == record.id else { return nil }
        return record.lines.last { $0.start <= player.time + 0.05 }?.id
    }

    private func toggle(_ line: TranscriptLine) {
        if player.isPlaying, line.id == currentID { return player.pause() }
        playbackFailed = !player.play(record, from: line.start)
    }

    private func edit(_ line: TranscriptLine) {
        player.pause()
        draft = line.text
        editing = line.id
    }

    private func editor(_ line: TranscriptLine) -> some View {
        HStack(alignment: .top, spacing: 0) {
            LineLabel(line: line, icon: "play.fill", tint: Theme.green)
            VStack(alignment: .trailing, spacing: 14) {
                TextField("", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .lineSpacing(5)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.blue, lineWidth: 1))
                HStack(spacing: 14) {
                    Button { editing = nil } label: {
                        Text("取消").font(.system(size: 14)).foregroundStyle(Theme.secondary).frame(height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    Button("保存") { save(line) }
                        .buttonStyle(PrimaryButtonStyle(height: 32, horizontalPadding: 19))
                        .disabled(draft.trimmed.isEmpty)
                }
            }
            .padding(.leading, -10)
        }
        .padding(.vertical, 13)
        .padding(.trailing, 18)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.group))
    }

    /// 保存改正：用户已经看过这句，待确认的标记一并去掉；时间不变
    private func save(_ line: TranscriptLine) {
        store.update(record.id) { record in
            guard let index = record.lines.firstIndex(where: { $0.id == line.id }) else { return }
            record.lines[index].text = draft.trimmed
            record.lines[index].unsure = []
        }
        editing = nil
    }

    /// 底部播放器
    private var playback: some View {
        let isLoaded = player.recordID == record.id, time = isLoaded ? player.time : 0
        return HStack(spacing: 17) {
            Button {
                if isLoaded, player.isPlaying { player.pause() } else {
                    // 放完了再点，从头开始
                    playbackFailed = !player.play(record, from: time >= record.duration - 0.5 ? 0 : time)
                }
            } label: {
                Image(systemName: isLoaded && player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.onBlack)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Theme.black))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isLoaded && player.isPlaying ? "暂停" : "播放")
            Text(time.clockText).foregroundStyle(Theme.text)
            ProgressTrack(fraction: record.duration > 0 ? time / record.duration : 0) { player.seek(record, to: $0 * record.duration) }
            Text(record.duration.clockText).foregroundStyle(Theme.secondary)
        }
        .font(.system(size: 13).monospacedDigit())
        .padding(.leading, 16)
        .padding(.trailing, 30)
        .frame(height: 62)
        .groupSurface(radius: 15)
        .disabled(InterviewSession.shared.phase != .idle)
    }
}

/// 播放图标 + 时间 + 说话人
private struct LineLabel: View {
    let line: TranscriptLine
    let icon: String
    var tint: Color?

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: icon).font(.system(size: 9)).foregroundStyle(tint ?? Theme.muted).frame(width: 16)
            Text(line.start.clockText)
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(tint ?? Theme.muted)
                .frame(width: 64, alignment: .leading)
                .padding(.leading, 8)
            Text(line.speaker.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(line.speaker == .me ? Theme.green : Theme.blue)
                .frame(width: 72, alignment: .leading)
        }
        .frame(height: 25)
        .padding(.leading, 16)
    }
}

/// 文稿的一行
private struct TranscriptRow: View {
    let line: TranscriptLine
    let isCurrent: Bool
    let isPlaying: Bool
    let onPlay: () -> Void
    let onEdit: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            LineLabel(line: line, icon: isPlaying ? "pause.fill" : "play.fill", tint: isPlaying ? Theme.green : nil)
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.marked(line)).font(.system(size: 16)).lineSpacing(5).foregroundStyle(Theme.text)
                if let chinese = line.chinese { Text(chinese).font(.system(size: 14)).foregroundStyle(Theme.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
            Button(action: onEdit) {
                HStack(spacing: 8) {
                    Image(systemName: "pencil").font(.system(size: 12))
                    Text("改正").font(.system(size: 13))
                }
                .foregroundStyle(Theme.secondary)
                .frame(width: 84, height: 25)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || isCurrent ? 1 : 0)
            .padding(.trailing, 14)
        }
        .padding(.vertical, 18)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(isCurrent || hovering ? Theme.group : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
        .onHover { hovering = $0 }
        .accessibilityAction(named: "回听", onPlay)
    }

    /// 没把握的词加底色和虚线
    static func marked(_ line: TranscriptLine) -> AttributedString {
        var text = AttributedString(line.text)
        for range in line.unsure where range.upperBound <= line.text.count {
            let lower = text.index(text.startIndex, offsetByCharacters: range.lowerBound)
            let upper = text.index(lower, offsetByCharacters: range.count)
            text[lower..<upper].foregroundColor = Theme.unsureText
            text[lower..<upper].backgroundColor = Theme.unsureFill
            text[lower..<upper].underlineStyle = Text.LineStyle(pattern: .dash, color: Theme.unsureText)
        }
        return text
    }
}

/// 播放进度条，可点可拖
private struct ProgressTrack: View {
    let fraction: Double
    let onSeek: (Double) -> Void
    /// 拖动中先只移动滑块，松手再跳
    @State private var dragged: Double?

    var body: some View {
        GeometryReader { geo in
            let shown = min(max(dragged ?? fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track).frame(height: 4)
                Capsule().fill(Theme.green).frame(width: geo.size.width * shown, height: 4)
                Circle().fill(Theme.green).frame(width: 12, height: 12).offset(x: geo.size.width * shown - 6)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { dragged = $0.location.x / geo.size.width }
                .onEnded {
                    onSeek(min(max($0.location.x / geo.size.width, 0), 1))
                    dragged = nil
                })
        }
        .frame(height: 20)
    }
}
