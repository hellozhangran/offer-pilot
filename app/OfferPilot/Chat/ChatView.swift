import SwiftUI
import SwiftData

/// 对话页：没有对话时是欢迎页，只有一个输入框；有对话时是消息列表 + 底部输入框
struct ChatView: View {
    let conversation: Conversation?
    let titleInset: CGFloat
    /// 欢迎页发出第一句后，切到新建的对话
    let onCreate: (Conversation) -> Void

    @Environment(\.modelContext) private var context
    private let chat = ChatController.shared
    static let columnWidth: CGFloat = 744

    var body: some View {
        // 选 AI 的浮层会超出输入框和消息列表，统一画在整页最上面
        page.agentPickerHost()
    }

    @ViewBuilder private var page: some View {
        if let conversation {
            VStack(spacing: 0) {
                Text(conversation.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 74)
                    .padding(.leading, titleInset)
                    .padding(.trailing, 32)
                MessageList(conversation: conversation)
                composer.padding(.top, 12).padding(.bottom, 38)
            }
        } else {
            VStack(spacing: 0) {
                Image("LogoMarkLarge").resizable().frame(width: 46, height: 46)
                Text("今天想聊聊哪份工作？")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.top, 16)
                    .padding(.bottom, 30)
                composer
            }
            // 设计稿里整体略高于正中
            .padding(.bottom, 72)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var composer: some View {
        Composer(
            placeholder: conversation == nil ? "聊聊你的求职进展，或粘贴招聘链接…" : "继续对话…",
            isReplying: conversation.map(chat.isReplying) ?? false,
            onSend: { text, attachment in
                let target = chat.send(text, attachment: attachment, to: conversation, context: context)
                if conversation == nil { onCreate(target) }
            },
            onStop: { if let conversation { chat.stop(conversation) } }
        )
        .frame(maxWidth: Self.columnWidth)
        .padding(.horizontal, 32)
    }
}

/// 消息列表：居中一列，新消息自动滚到底
private struct MessageList: View {
    let conversation: Conversation
    private let chat = ChatController.shared
    private static let bottomID = "bottom"

    var body: some View {
        let messages = conversation.sortedMessages
        // 复盘对话用专门的排版，时间可以点击回听
        let interview = InterviewStore.shared.record(reviewedIn: conversation.id)
        let streaming = chat.replies[conversation.id]
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    ForEach(messages) { message in
                        if message.isUser {
                            UserBubble(message: message)
                        } else {
                            AssistantRow { AssistantContent(message: message, interview: interview) }
                        }
                    }
                    if let streaming {
                        AssistantRow {
                            if streaming.isEmpty { ThinkingLabel() } else { ReplyText(text: streaming, interview: interview) }
                        }
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .frame(maxWidth: ChatView.columnWidth)
                .padding(.top, 40)
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity)
            }
            .onDisappear { if interview != nil { InterviewPlayer.shared.stop() } }
            .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            .onChange(of: messages.count) { withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
            .onChange(of: streaming) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        }
    }
}

/// 用户消息：靠右气泡，附件在文字上方；只发链接时带链接图标
private struct UserBubble: View {
    let message: ChatMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 复盘的文稿是自动带上的，不当附件显示
            if let name = message.attachmentName, name != InterviewReview.attachmentName { AttachmentTile(name: name) }
            if !message.text.isEmpty {
                if JobLedger.isOnlyLink(message.text) {
                    HStack(spacing: 9) {
                        Image(systemName: "link").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                        Text(verbatim: message.text).font(.system(size: 14, weight: .medium))
                    }
                } else {
                    Text(verbatim: message.text).font(.system(size: 16)).lineSpacing(5)
                }
            }
        }
        .foregroundStyle(Theme.text)
        .textSelection(.enabled)
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.side))
        .padding(.leading, 80)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// AI 消息外壳：左侧头像，右侧内容
private struct AssistantRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image("LogoMark")
                .renderingMode(.template)
                .resizable()
                .frame(width: 20, height: 20)
                .foregroundStyle(Theme.onBlack)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.black))
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(.top, 5)
            Spacer(minLength: 0)
        }
    }
}

/// AI 正文：复盘对话带标题和回听按钮，其余是普通文字
private struct ReplyText: View {
    let text: String
    let interview: InterviewRecord?

    var body: some View {
        if let interview { ReviewText(text: text, record: interview) } else { MessageText(text) }
    }
}

/// AI 正文；只识别加粗、链接等行内格式，换行原样保留
private struct MessageText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        Text((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text))
            .font(.system(size: 16))
            .lineSpacing(5)
            .foregroundStyle(Theme.text)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// 等待回复：文字 + 三个依次变淡的点
private struct ThinkingLabel: View {
    var body: some View {
        HStack(spacing: 9) {
            Text("正在整理").font(.system(size: 14)).foregroundStyle(Theme.secondary)
            TimelineView(.periodic(from: .now, by: 0.35)) { timeline in
                let step = Int(timeline.date.timeIntervalSinceReferenceDate / 0.35) % 3
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle().fill(Theme.text).frame(width: 5, height: 5).opacity(index == step ? 1 : 0.4)
                    }
                }
            }
        }
        .frame(height: 20)
    }
}

/// 一条 AI 回复的全部内容：文字、卡片、回执、错误
private struct AssistantContent: View {
    let message: ChatMessage
    let interview: InterviewRecord?
    @Environment(\.modelContext) private var context
    private let chat = ChatController.shared

    var body: some View {
        let payload = message.payload
        if let error = message.errorText {
            FailureCard(
                detail: error,
                failedID: chat.failedChoices[message.id] ?? chat.choice?.id,
                canRetry: message.conversation?.sortedMessages.last?.id == message.id
            ) { choice in
                if let choice { chat.select(choice) }
                chat.retry(message, context: context)
            }
        } else {
            if !message.text.isEmpty { ReplyText(text: message.text, interview: interview) }
            if let preview = payload.preview {
                PreviewCard(preview: preview, status: payload.undo == .done ? nil : payload.changes.first?.newStatus) {
                    chat.savePreview(message, context: context)
                }
            } else if let question = payload.question, payload.changes.isEmpty {
                QuestionCard(question: question, isAnswered: payload.problem != nil) { job in
                    chat.choose(job, in: message, context: context)
                }
            } else if !payload.changes.isEmpty {
                ChangesCard(changes: payload.changes, isUndone: payload.undo == .done)
            }
            if !payload.changes.isEmpty {
                UndoReceipt(payload: payload) { chat.undo(message, context: context) }
            }
            if let problem = payload.problem {
                Label(problem, systemImage: "info.circle").font(.system(size: 13)).foregroundStyle(Theme.orange)
            }
        }
    }
}
