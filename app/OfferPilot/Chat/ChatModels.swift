import Foundation
import SwiftData

/// 一个对话；求职数据不属于某个对话，所有对话共用同一份看板
@Model
final class Conversation {
    static let untitled = "新建对话"

    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    @Relationship(deleteRule: .cascade, inverse: \ChatMessage.conversation)
    var messages: [ChatMessage]
    /// [程序名: AgentSession] 的 JSON
    var sessionsData: Data?

    init() {
        id = UUID()
        title = Self.untitled
        createdAt = .now
        updatedAt = .now
        messages = []
    }

    /// 每个程序各自的会话，接着它继续，读过的文件、跑过的命令才都还记得
    var sessions: [String: AgentSession] {
        get { sessionsData.flatMap { try? JSONDecoder().decode([String: AgentSession].self, from: $0) } ?? [:] }
        set { sessionsData = try? JSONEncoder().encode(newValue) }
    }

    /// SwiftData 的关系数组不保证顺序，统一按时间排
    var sortedMessages: [ChatMessage] { messages.sorted { $0.createdAt < $1.createdAt } }
}

/// Codex 或 Claude Code 里对应的那个会话
struct AgentSession: Codable {
    let id: String
    /// 到这个时间为止的消息它都知道；之后的（例如中途换别的程序聊的）下次补给它
    var syncedAt = Date.distantPast
}

/// 一条消息；AI 消息可附带对看板的改动、链接预览或岗位选择
@Model
final class ChatMessage {
    var id: UUID
    var isUser: Bool
    var text: String
    var createdAt: Date
    var attachmentName: String?
    var attachmentText: String?
    /// 这次回复失败的原因；有值时界面显示「连不上」提示和重试
    var errorText: String?
    /// ReplyPayload 的 JSON
    var payloadData: Data?
    var conversation: Conversation?

    init(isUser: Bool, text: String, attachment: Attachment? = nil, errorText: String? = nil) {
        id = UUID()
        self.isUser = isUser
        self.text = text
        createdAt = .now
        attachmentName = attachment?.name
        attachmentText = attachment?.text
        self.errorText = errorText
    }

    var payload: ReplyPayload {
        get { payloadData.flatMap { try? JSONDecoder().decode(ReplyPayload.self, from: $0) } ?? ReplyPayload() }
        set { payloadData = try? JSONEncoder().encode(newValue) }
    }
}

/// AI 回复里和看板有关的部分
struct ReplyPayload: Codable {
    enum UndoState: String, Codable { case available, done, blocked }

    var changes: [JobChange] = []
    var undo = UndoState.available
    var preview: JobPreview?
    var question: JobQuestion?
    /// AI 说要改、但没改成的提示
    var problem: String?
}

/// 对一条岗位的一次改动；存下前后值，撤销时只退回这一次
struct JobChange: Codable, Identifiable {
    enum Kind: String, Codable { case added, updated }

    var id = UUID()
    let jobID: UUID
    let kind: Kind
    let company: String
    let oldTitle: String
    let newTitle: String
    let oldURL: String
    let newURL: String
    let oldStatus: ApplicationStatus
    let newStatus: ApplicationStatus
    var appliedAt: Date?
    /// 改的是别的对话记下的岗位时，标明来自哪个对话
    var sourceTitle: String?
}

/// 招聘链接的解析结果，用户点「记为待投」才进看板
struct JobPreview: Codable {
    let company: String
    let title: String
    let url: String
}

/// 同一家公司有多个岗位时，让用户选是哪一个
struct JobQuestion: Codable {
    let jobIDs: [UUID]
    let newStatus: ApplicationStatus
}
