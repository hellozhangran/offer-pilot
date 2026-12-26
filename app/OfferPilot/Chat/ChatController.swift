import Foundation
import Observation
import SwiftData

/// 对话总控：发消息、停止、重试、撤销，以及处理卡片上的点击
@MainActor
@Observable
final class ChatController {
    static let shared = ChatController()

    /// 正在进行的回复；key 是对话 id，切走再回来仍能看到进度
    private(set) var replies: [UUID: String] = [:]
    /// 这台 Mac 上找到的接入方式；nil 表示还没检测完
    private(set) var connections: [AgentConnection]?
    private(set) var isDetecting = false
    /// 用户选过的接入方式；没选过就用第一个
    private(set) var selectedID: String?
    /// 上次发送失败的接入方式，直到它再次发送成功
    private(set) var failedIDs: Set<String> = []
    /// 每张失败卡片当时用的接入方式；只在本次运行内记得
    private(set) var failedRoutes: [UUID: String] = [:]

    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var detection: Task<[AgentConnection], Never>?
    private static let connectionKey = "agentConnection"

    private init() { selectedID = UserDefaults.standard.string(forKey: Self.connectionKey) }

    /// 当前要用的接入方式。选过的那条消失时返回 nil，不自动换：
    /// 换一条就是把聊天内容发给另一家服务、花另一个账号的钱，要用户自己点
    var connection: AgentConnection? {
        guard let selectedID else { return connections?.first }
        return connections?.first { $0.id == selectedID }
    }

    func select(_ connection: AgentConnection) {
        selectedID = connection.id
        UserDefaults.standard.set(connection.id, forKey: Self.connectionKey)
    }

    /// 检测本机 AI；同时多处调用只跑一次。refresh 用于用户刚改完配置或重新登录
    @discardableResult
    func detect(refresh: Bool = false) async -> [AgentConnection] {
        if let detection { return await detection.value }
        if let connections, !refresh { return connections }
        let task = Task.detached { AgentDetector.detect() }
        detection = task
        isDetecting = true
        let result = await task.value
        connections = result
        detection = nil
        isDetecting = false
        return result
    }

    func isReplying(_ conversation: Conversation) -> Bool { replies[conversation.id] != nil }

    /// 发一条消息；conversation 为空时新建对话并返回
    @discardableResult
    func send(_ text: String, attachment: Attachment?, to conversation: Conversation?, context: ModelContext) -> Conversation {
        let target = conversation ?? Conversation()
        if conversation == nil { context.insert(target) }
        append(ChatMessage(isUser: true, text: text, attachment: attachment), to: target, context: context)
        reply(in: target, context: context)
        return target
    }

    /// 停止回复；已经出来的文字保留，但不改看板
    func stop(_ conversation: Conversation) { tasks[conversation.id]?.cancel() }

    /// 失败后重试：去掉失败提示，用原来的话再问一次
    func retry(_ message: ChatMessage, context: ModelContext) {
        guard let conversation = message.conversation, !isReplying(conversation) else { return }
        conversation.messages.removeAll { $0.id == message.id }
        context.delete(message)
        // 用户多半是修好了配置才来重试，重新读一遍
        reply(in: conversation, context: context, refresh: true)
    }

    /// 跑一轮：抓链接 → 问 AI → 改看板 → 落库
    private func reply(in conversation: Conversation, context: ModelContext, refresh: Bool = false) {
        let id = conversation.id
        guard replies[id] == nil, let question = conversation.sortedMessages.last, question.isUser else { return }
        replies[id] = ""
        tasks[id] = Task {
            var used: AgentConnection?
            defer {
                replies[id] = nil
                tasks[id] = nil
                try? context.save()
            }
            do {
                let found = await detect(refresh: refresh)
                guard let connection else { throw found.isEmpty ? AgentError.notFound : AgentError.connectionLost }
                used = connection
                let pages = await JobPageFetcher.pages(in: question.text)
                let ledger = JobLedger(context: context)
                let jobs = ledger.jobs()
                let prompt = AgentProtocol.prompt(messages: conversation.sortedMessages, jobs: jobs, pages: pages)
                let raw = try await AgentRunner.run(connection, prompt: prompt) { soFar in
                    let visible = AgentProtocol.visibleText(soFar)
                    // 用 if 而不是直接赋值：结束后迟到的回调不能把状态写回来
                    Task { @MainActor in if self.replies[id] != nil { self.replies[id] = visible } }
                }
                failedIDs.remove(connection.id)
                finish(AgentProtocol.parse(raw), jobs: jobs, question: question, conversation: conversation, ledger: ledger)
            } catch {
                if Task.isCancelled {
                    let partial = replies[id] ?? ""
                    append(ChatMessage(isUser: false, text: partial.isEmpty ? "已停止回复。" : partial), to: conversation, context: context)
                } else {
                    let message = ChatMessage(isUser: false, text: "", errorText: error.localizedDescription)
                    if let used {
                        failedIDs.insert(used.id)
                        failedRoutes[message.id] = used.id
                    }
                    append(message, to: conversation, context: context)
                }
            }
        }
    }

    /// 回复成功：执行看板操作并存下消息；标题只在第一次命名
    private func finish(
        _ reply: AgentReply, jobs: [JobApplication], question: ChatMessage, conversation: Conversation, ledger: JobLedger
    ) {
        var payload = ledger.apply(reply.operations, jobs: jobs, userText: question.text, in: conversation)
        if reply.isMalformed { payload.problem = "这次没能更新到看板，请再说一次。" }
        let message = ChatMessage(isUser: false, text: reply.text)
        message.payload = payload
        append(message, to: conversation, context: ledger.context)
        if conversation.title == Conversation.untitled {
            let fallback = question.text.isEmpty ? question.attachmentName ?? Conversation.untitled : question.text
            conversation.title = String((reply.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback).prefix(24))
        }
    }

    private func append(_ message: ChatMessage, to conversation: Conversation, context: ModelContext) {
        context.insert(message)
        message.conversation = conversation
        conversation.updatedAt = .now
        try? context.save()
    }

    // MARK: - 卡片上的操作

    /// 撤销这条消息带来的改动
    func undo(_ message: ChatMessage, context: ModelContext) {
        var payload = message.payload
        guard payload.undo == .available, !payload.changes.isEmpty else { return }
        payload.undo = JobLedger(context: context).undo(payload.changes) ? .done : .blocked
        message.payload = payload
        try? context.save()
    }

    /// 链接预览点「记为待投」；撤销之后可以再点一次
    func savePreview(_ message: ChatMessage, context: ModelContext) {
        var payload = message.payload
        guard let preview = payload.preview, payload.changes.isEmpty || payload.undo == .done,
              let conversation = message.conversation else { return }
        payload.changes = [JobLedger(context: context).add(
            company: preview.company, title: preview.title, url: preview.url, status: .wishlist, appliedAt: nil, in: conversation
        )]
        payload.undo = .available
        message.payload = payload
        try? context.save()
    }

    /// 多个岗位里选定一个，再更新它
    func choose(_ job: JobApplication, in message: ChatMessage, context: ModelContext) {
        var payload = message.payload
        guard let question = payload.question, payload.changes.isEmpty, let conversation = message.conversation else { return }
        let change = JobLedger(context: context).update(
            job, status: question.newStatus, title: nil, url: nil, appliedAt: nil, in: conversation
        )
        if let change {
            payload.changes = [change]
        } else {
            payload.problem = "这个岗位已经是「\(question.newStatus.title)」了，不用更新。"
        }
        message.payload = payload
        try? context.save()
    }
}
