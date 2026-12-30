import AppKit
import Observation
import SwiftData

/// 用哪个程序的哪个模型
struct AgentChoice: Identifiable {
    let connection: AgentConnection
    let model: AgentModel
    var id: String { "\(connection.engine.rawValue)/\(model.id)" }
}

/// 对话总控：发消息、停止、重试、撤销，以及处理卡片上的点击
@MainActor
@Observable
final class ChatController {
    static let shared = ChatController()

    /// 正在进行的回复；key 是对话 id，切走再回来仍能看到进度
    private(set) var replies: [UUID: String] = [:]
    /// 这台 Mac 上找到的程序；nil 表示还没检测完
    private(set) var connections: [AgentConnection]?
    private(set) var isDetecting = false
    /// 用户选过的程序；没选过就用第一个
    private(set) var selectedEngine: AgentEngine?
    /// 每个程序选过的模型；没选过就跟终端的默认一致
    private(set) var selectedModels: [String: String]
    /// 上次发送失败的选择，直到它再次发送成功
    private(set) var failedIDs: Set<String> = []
    /// 每张失败卡片当时用的是哪个；只在本次运行内记得
    private(set) var failedChoices: [UUID: String] = [:]

    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    /// 回复途中被删掉的对话
    @ObservationIgnored private var deletedIDs: Set<UUID> = []
    @ObservationIgnored private var detection: Task<[AgentConnection], Never>?
    private static let engineKey = "agentEngine", modelsKey = "agentModels"

    private init() {
        selectedEngine = UserDefaults.standard.string(forKey: Self.engineKey).flatMap(AgentEngine.init)
        selectedModels = UserDefaults.standard.dictionary(forKey: Self.modelsKey) as? [String: String] ?? [:]
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            AgentRunner.terminateAll()
        }
    }

    /// 所有能选的「程序 + 模型」
    var choices: [AgentChoice] {
        (connections ?? []).flatMap { connection in connection.models.map { AgentChoice(connection: connection, model: $0) } }
    }

    /// 当前要用的程序和模型。选过的程序消失时返回 nil，不自动换：
    /// 换一个就是把聊天内容发给另一家、花另一份钱，要用户自己点
    var choice: AgentChoice? {
        guard let connection = selectedEngine.map({ engine in connections?.first { $0.engine == engine } }) ?? connections?.first
        else { return nil }
        let saved = connection.models.first { $0.id == selectedModels[connection.engine.rawValue] }
        return AgentChoice(connection: connection, model: saved ?? connection.defaultModel)
    }

    func select(_ choice: AgentChoice) {
        selectedEngine = choice.connection.engine
        // 选的就是默认模型时不记死，用户以后在终端里换了默认，这里跟着换
        selectedModels[choice.connection.engine.rawValue] = choice.model.isDefault ? nil : choice.model.id
        UserDefaults.standard.set(choice.connection.engine.rawValue, forKey: Self.engineKey)
        UserDefaults.standard.set(selectedModels, forKey: Self.modelsKey)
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

    /// 复盘一场面试：带上文稿新开一个对话；已经复盘过就直接回到那个对话
    func review(_ record: InterviewRecord, context: ModelContext) -> Conversation {
        if let id = record.reviewID,
           let existing = try? context.fetch(FetchDescriptor<Conversation>(predicate: #Predicate { $0.id == id })).first {
            return existing
        }
        let conversation = Conversation()
        conversation.title = record.job == nil ? "\(record.dayText)面试复盘" : "\(record.title) 面试复盘"
        context.insert(conversation)
        // 先记下对应关系，回复时才知道这是复盘
        InterviewStore.shared.update(record.id) { $0.reviewID = conversation.id }
        let transcript = Attachment(name: InterviewReview.attachmentName, text: InterviewReview.transcript(record))
        return send(InterviewReview.question(record), attachment: transcript, to: conversation, context: context)
    }

    /// 停止回复；已经出来的文字保留，但不改看板
    func stop(_ conversation: Conversation) { tasks[conversation.id]?.cancel() }

    /// 删除对话和里面的消息；看板是所有对话共用的，不跟着删
    func delete(_ conversation: Conversation, context: ModelContext) {
        // 还在回复就先停掉，并记下来，免得它收尾时又往已删的对话里写
        if let task = tasks[conversation.id] {
            deletedIDs.insert(conversation.id)
            task.cancel()
        }
        // 实测只删对话时，消息仍会留在数据库里（级联没生效），所以逐条删
        conversation.messages.forEach(context.delete)
        context.delete(conversation)
        try? context.save()
    }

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
            var used: AgentChoice?
            defer {
                replies[id] = nil
                tasks[id] = nil
                deletedIDs.remove(id)
                try? context.save()
            }
            do {
                let found = await detect(refresh: refresh)
                // 每次等待回来都先看有没有被取消：对话可能已经删了，再读它的内容会崩
                try Task.checkCancellation()
                guard let choice else { throw found.isEmpty ? AgentError.notFound : AgentError.connectionLost }
                used = choice
                let pages = await JobPageFetcher.pages(in: question.text)
                try Task.checkCancellation()
                let ledger = JobLedger(context: context)
                let jobs = ledger.jobs()
                let raw: String
                do {
                    raw = try await ask(choice, in: conversation, jobs: jobs, pages: pages)
                } catch AgentError.sessionLost {
                    // 会话记录被清掉了：带上全部聊天内容重新开一个
                    try Task.checkCancellation()
                    conversation.sessions[choice.connection.engine.rawValue] = nil
                    raw = try await ask(choice, in: conversation, jobs: jobs, pages: pages)
                }
                try Task.checkCancellation()
                failedIDs.remove(choice.id)
                finish(AgentProtocol.parse(raw), jobs: jobs, question: question, conversation: conversation, ledger: ledger)
                conversation.sessions[choice.connection.engine.rawValue]?.syncedAt = .now
            } catch {
                if deletedIDs.contains(id) { return }
                if Task.isCancelled {
                    let partial = replies[id] ?? ""
                    append(ChatMessage(isUser: false, text: partial.isEmpty ? "已停止回复。" : partial), to: conversation, context: context)
                } else {
                    let message = ChatMessage(isUser: false, text: "", errorText: error.localizedDescription)
                    if let used {
                        failedIDs.insert(used.id)
                        failedChoices[message.id] = used.id
                    }
                    append(message, to: conversation, context: context)
                }
            }
        }
    }

    /// 问一次 AI：有会话就接着聊，只补它没见过的消息；没有就新开，带上全部聊天内容
    private func ask(_ choice: AgentChoice, in conversation: Conversation, jobs: [JobApplication], pages: [JobPage]) async throws -> String {
        let id = conversation.id, engine = choice.connection.engine.rawValue, session = conversation.sessions[engine]
        let prompt = AgentProtocol.prompt(
            messages: conversation.sortedMessages, since: session?.syncedAt ?? .distantPast, jobs: jobs, pages: pages,
            isReview: InterviewStore.shared.record(reviewedIn: id) != nil
        )
        return try await AgentRunner.run(
            choice.connection, model: choice.model.isDefault ? nil : choice.model.id, session: session?.id, prompt: prompt
        ) { sessionID in
            // 马上记下，中途停止后还能接着聊；对话已删或这轮已结束就不再写
            Task { @MainActor in
                guard self.replies[id] != nil, !self.deletedIDs.contains(id), conversation.sessions[engine]?.id != sessionID else { return }
                conversation.sessions[engine] = AgentSession(id: sessionID, syncedAt: session?.syncedAt ?? .distantPast)
            }
        } onText: { soFar in
            let visible = AgentProtocol.visibleText(soFar)
            // 用 if 而不是直接赋值：结束后迟到的回调不能把状态写回来
            Task { @MainActor in if self.replies[id] != nil { self.replies[id] = visible } }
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
