import Foundation
import SwiftData

/// 看板数据的唯一改动入口：AI 只能提出固定的几种操作，由这里校验后落库，并支持撤销
@MainActor
struct JobLedger {
    let context: ModelContext

    /// 看板上全部岗位，按记下的先后排；顺序也决定了给 AI 看的短编号
    func jobs() -> [JobApplication] {
        (try? context.fetch(FetchDescriptor<JobApplication>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    /// 执行 AI 提出的操作
    /// - jobs: 发给 AI 时的岗位列表，短编号 J1、J2… 按它的下标对应
    /// - userText: 用户这次说的话，只发了链接时不允许直接入库
    func apply(_ operations: [AgentOperation], jobs: [JobApplication], userText: String, in conversation: Conversation) -> ReplyPayload {
        var payload = ReplyPayload()
        var failed = false
        for operation in operations {
            switch operation.op {
            case "add":
                guard let company = operation.company?.trimmed, !company.isEmpty else { failed = true; continue }
                let title = operation.title?.trimmed ?? ""
                let url = operation.url?.trimmed ?? ""
                // 光发一个链接不代表要投，只给预览
                if Self.isOnlyLink(userText) {
                    payload.preview = JobPreview(company: company, title: title, url: url)
                    continue
                }
                guard let status = operation.jobStatus else { failed = true; continue }
                // 同一个岗位已经记过就更新它，不重复建卡片
                if let existing = duplicate(company: company, title: title, url: url) {
                    if let change = update(existing, status: status, title: nil, url: nil, appliedAt: operation.appliedDate, in: conversation) {
                        payload.changes.append(change)
                    }
                    continue
                }
                payload.changes.append(add(
                    company: company, title: title, url: url, status: status, appliedAt: operation.appliedDate, in: conversation
                ))
            case "update":
                guard let job = Self.job(operation.id, in: jobs), !job.isDeleted,
                      operation.status == nil || operation.jobStatus != nil else { failed = true; continue }
                if let change = update(
                    job, status: operation.jobStatus, title: operation.title?.trimmed, url: operation.url?.trimmed,
                    appliedAt: operation.appliedDate, in: conversation
                ) {
                    payload.changes.append(change)
                }
            case "preview":
                guard let company = operation.company?.trimmed, !company.isEmpty else { failed = true; continue }
                payload.preview = JobPreview(
                    company: company, title: operation.title?.trimmed ?? "", url: operation.url?.trimmed ?? ""
                )
            case "ask":
                let candidates = (operation.ids ?? []).compactMap { Self.job($0, in: jobs)?.id }
                guard candidates.count >= 2, let status = operation.jobStatus else { failed = true; continue }
                payload.question = JobQuestion(jobIDs: candidates, newStatus: status)
            default:
                failed = true
            }
        }
        if failed { payload.problem = "有内容没能更新到看板，请换个说法再试一次。" }
        return payload
    }

    /// 新增一条岗位
    func add(
        company: String, title: String, url: String, status: ApplicationStatus, appliedAt: Date?, in conversation: Conversation
    ) -> JobChange {
        let job = JobApplication(company: company, title: title, jobURL: url, status: status)
        job.appliedAt = appliedAt
        job.sourceConversationID = conversation.id
        context.insert(job)
        return JobChange(
            jobID: job.id, kind: .added, company: company, oldTitle: "", newTitle: title, oldURL: "", newURL: url,
            oldStatus: status, newStatus: status, appliedAt: appliedAt
        )
    }

    /// 更新一条岗位；没有实际变化时返回 nil
    func update(
        _ job: JobApplication, status: ApplicationStatus?, title: String?, url: String?, appliedAt: Date?, in conversation: Conversation
    ) -> JobChange? {
        let newStatus = status ?? job.status
        let newTitle = title.flatMap { $0.isEmpty ? nil : $0 } ?? job.title
        let newURL = url.flatMap { $0.isEmpty ? nil : $0 } ?? job.jobURL
        guard newStatus != job.status || newTitle != job.title || newURL != job.jobURL else { return nil }
        let change = JobChange(
            jobID: job.id, kind: .updated, company: job.company, oldTitle: job.title, newTitle: newTitle,
            oldURL: job.jobURL, newURL: newURL, oldStatus: job.status, newStatus: newStatus,
            // 只有这次才补上投递日期时才记，撤销时据此清掉
            appliedAt: job.appliedAt == nil ? appliedAt : nil,
            sourceTitle: sourceTitle(of: job, in: conversation)
        )
        job.title = newTitle
        job.jobURL = newURL
        job.status = newStatus
        if job.appliedAt == nil { job.appliedAt = appliedAt }
        return change
    }

    /// 撤销一条消息带来的全部改动；之后又改过的岗位不动，避免冲掉新进度
    func undo(_ changes: [JobChange]) -> Bool {
        let current = Dictionary(uniqueKeysWithValues: jobs().map { ($0.id, $0) })
        // 先整体检查一遍，要么全撤要么不撤；同一岗位被改多次时，只有最后一次才该和现状一致
        let latest = Dictionary(changes.map { ($0.jobID, $0) }, uniquingKeysWith: { $1 })
        for change in latest.values {
            guard let job = current[change.jobID], job.status == change.newStatus,
                  job.title == change.newTitle, job.jobURL == change.newURL else { return false }
        }
        for change in changes.reversed() {
            guard let job = current[change.jobID] else { continue }
            switch change.kind {
            case .added:
                context.delete(job)
            case .updated:
                job.title = change.oldTitle
                job.jobURL = change.oldURL
                job.status = change.oldStatus
                if change.appliedAt != nil { job.appliedAt = nil }
            }
        }
        return true
    }

    /// 公司和岗位名都相同，或链接相同，视为同一个岗位；岗位名缺失时无法判断，不算重复
    private func duplicate(company: String, title: String, url: String) -> JobApplication? {
        jobs().first { job in
            if !url.isEmpty, job.jobURL == url { return true }
            return !title.isEmpty && job.company.caseInsensitiveCompare(company) == .orderedSame
                && job.title.caseInsensitiveCompare(title) == .orderedSame
        }
    }

    /// 岗位是别的对话记下的，返回那个对话的标题
    private func sourceTitle(of job: JobApplication, in conversation: Conversation) -> String? {
        guard let source = job.sourceConversationID, source != conversation.id else { return nil }
        let descriptor = FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == source })
        return try? context.fetch(descriptor).first?.title
    }

    /// 短编号 J1 → 列表里的第 1 个
    private static func job(_ shortID: String?, in jobs: [JobApplication]) -> JobApplication? {
        guard let shortID, shortID.hasPrefix("J"), let number = Int(shortID.dropFirst()),
              jobs.indices.contains(number - 1) else { return nil }
        return jobs[number - 1]
    }

    /// 整条消息就是一个网址
    static func isOnlyLink(_ text: String) -> Bool {
        let trimmed = text.trimmed
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed) else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil
    }
}
