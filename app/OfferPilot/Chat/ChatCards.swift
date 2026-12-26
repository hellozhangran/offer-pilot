import SwiftUI
import SwiftData

/// 看板改动卡片：每条岗位一行，状态变化显示「已投 → 一面」；撤销后显示恢复的样子
struct ChangesCard: View {
    let changes: [JobChange]
    let isUndone: Bool

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(changes.enumerated()), id: \.element.id) { index, change in
                if index > 0 { Theme.line.frame(height: 1) }
                JobRow(company: change.company, title: isUndone && change.kind == .updated ? change.oldTitle : change.newTitle) {
                    trailing(change)
                }
                if let source = change.sourceTitle {
                    Theme.line.frame(height: 1)
                    HStack(spacing: 7) {
                        Image(systemName: "bubble.left").font(.system(size: 12))
                        Text("来自对话")
                        Text(source).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer()
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .frame(height: 42)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 564)
        .cardSurface(radius: 14)
    }

    @ViewBuilder private func trailing(_ change: JobChange) -> some View {
        switch change.kind {
        case .added:
            if !isUndone {
                HStack(spacing: 12) {
                    if let date = change.appliedAt {
                        Text(Self.dayText(date)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }
                    StatusLabel(status: change.newStatus)
                }
            }
        case .updated:
            if isUndone {
                StatusLabel(status: change.oldStatus)
            } else if change.oldStatus == change.newStatus {
                StatusLabel(status: change.newStatus)
            } else {
                HStack(spacing: 12) {
                    StatusLabel(status: change.oldStatus, dimmed: true)
                    Image(systemName: "arrow.right").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    StatusLabel(status: change.newStatus)
                }
            }
        }
    }

    /// 今天、昨天，更早的显示几月几日
    static func dayText(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今天" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
    }
}

/// 岗位行：首字母色块 + 公司 + 岗位名，右侧自定义
private struct JobRow<Trailing: View>: View {
    let company: String
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            CompanyAvatar(company: company, size: 32, radius: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(company).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Text(title.isEmpty ? "岗位名待补充" : title).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            .lineLimit(1)
            Spacer(minLength: 12)
            trailing
        }
        .frame(height: 66)
    }
}

/// 招聘链接预览：没入库时右侧是「记为待投」，入库后换成状态
struct PreviewCard: View {
    let preview: JobPreview
    let status: ApplicationStatus?
    let onSave: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                CompanyAvatar(company: preview.company, size: 38, radius: 9)
                VStack(alignment: .leading, spacing: 3) {
                    Text(preview.title.isEmpty ? "岗位名待补充" : preview.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(preview.company).font(.system(size: 14)).foregroundStyle(Theme.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 12)
                if let status {
                    StatusLabel(status: status)
                } else {
                    Button("记为待投", action: onSave).buttonStyle(PrimaryButtonStyle())
                }
            }
            .frame(height: 46)
            if let url = URL(string: preview.url), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                Theme.line.frame(height: 1)
                Link(destination: url) {
                    HStack(spacing: 7) {
                        Image(systemName: "link").font(.system(size: 12))
                        Text(verbatim: preview.url).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "arrow.up.right").font(.system(size: 12))
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .frame(maxWidth: 620)
        .cardSurface(radius: 14)
    }
}

/// 同一家公司有多个岗位：列出来点选，选之前不改数据
struct QuestionCard: View {
    let question: JobQuestion
    let isAnswered: Bool
    let onChoose: (JobApplication) -> Void
    @Query private var jobs: [JobApplication]

    var body: some View {
        let candidates = question.jobIDs.compactMap { id in jobs.first { $0.id == id } }
        VStack(spacing: 0) {
            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, job in
                if index > 0 { Theme.line.frame(height: 1).padding(.horizontal, 16) }
                CandidateRow(job: job) { onChoose(job) }.disabled(isAnswered)
            }
        }
        .frame(maxWidth: 564)
        .cardSurface(radius: 14)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct CandidateRow: View {
    let job: JobApplication
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            JobRow(company: job.company, title: job.title) {
                HStack(spacing: 12) {
                    if let date = job.appliedAt {
                        Text(ChangesCard.dayText(date)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }
                    StatusLabel(status: job.status)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted)
                }
            }
            .padding(.horizontal, 16)
            .background(hovering ? Theme.group : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// 卡片下方的轻提示：已更新 · 撤销；撤销后说明恢复成什么
struct UndoReceipt: View {
    let payload: ReplyPayload
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            switch payload.undo {
            case .available:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green)
                Text("已更新投递看板")
                Text("·")
                Button(action: onUndo) {
                    Text("撤销").fontWeight(.medium).foregroundStyle(Theme.text).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            case .done:
                Image(systemName: "arrow.uturn.backward")
                Text(undoneText)
            case .blocked:
                Image(systemName: "info.circle")
                Text("这条记录之后又改过，请到投递看板里调整")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.secondary)
        .frame(height: 22)
    }

    private var undoneText: String {
        guard payload.changes.count == 1, let change = payload.changes.first else { return "已撤销，投递看板已恢复" }
        switch change.kind {
        case .added: return "已撤销，\(change.company) 已从看板移除"
        case .updated:
            return change.oldStatus == change.newStatus
                ? "已撤销，\(change.company) 已恢复" : "已撤销，\(change.company) 已恢复为「\(change.oldStatus.title)」"
        }
    }
}

/// 这条消息没发成功：说明原因，保证用户知道投递没被记录
struct FailureCard: View {
    let detail: String
    /// 刚失败的接入方式，不出现在「换一个 AI」里
    let failedID: String?
    /// 后面已经有新消息时不能再重发，只留说明
    let canRetry: Bool
    /// 传 nil 表示原样重试，否则改用指定的接入方式
    let onRetry: (AgentConnection?) -> Void

    private let chat = ChatController.shared
    @State private var isPicking = false

    init(detail: String, failedID: String?, canRetry: Bool, onRetry: @escaping (AgentConnection?) -> Void) {
        self.detail = detail
        self.failedID = failedID
        self.canRetry = canRetry
        self.onRetry = onRetry
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 14)).foregroundStyle(Theme.red).frame(width: 16)
                Text("这条消息发送失败").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
            }
            Text("\(detail)\n投递看板没有更新。")
                .font(.system(size: 14))
                .lineSpacing(5)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if canRetry {
                HStack(spacing: 10) {
                    Button("重试") { onRetry(nil) }.buttonStyle(PrimaryButtonStyle(horizontalPadding: 24))
                    if isPicking || chat.connections?.contains(where: { $0.id != failedID }) == true { alternativeButton }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: 552, alignment: .leading)
        .groupSurface()
    }

    private var alternativeButton: some View {
        Button { isPicking.toggle() } label: {
            HStack(spacing: 0) {
                Text("换一个 AI 重试")
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
            }
            .frame(width: 120)
        }
        .buttonStyle(OutlineButtonStyle(horizontalPadding: 18, fill: isPicking ? Theme.side : Theme.card))
        .agentPicker(isOpen: $isPicking, placement: .retry(excluding: failedID)) { onRetry($0) }
    }
}
