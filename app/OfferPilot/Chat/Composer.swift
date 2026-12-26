import SwiftUI

/// 输入框：回车发送，⌥回车换行；左下角是附件和当前 AI，右下角发送 / 停止
struct Composer: View {
    let placeholder: String
    let isReplying: Bool
    let onSend: (String, Attachment?) -> Void
    let onStop: () -> Void

    private let chat = ChatController.shared
    @State private var text = ""
    @State private var attachment: Attachment?
    @State private var attachmentError: String?
    @State private var isPickingFile = false
    @FocusState private var isFocused: Bool

    init(
        placeholder: String, isReplying: Bool,
        onSend: @escaping (String, Attachment?) -> Void, onStop: @escaping () -> Void
    ) {
        self.placeholder = placeholder
        self.isReplying = isReplying
        self.onSend = onSend
        self.onStop = onStop
    }

    private var canSend: Bool { !isReplying && (!text.trimmed.isEmpty || attachment != nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let attachment {
                AttachmentTile(name: attachment.name) { self.attachment = nil }
            }
            if let attachmentError {
                Text(attachmentError).font(.system(size: 13)).foregroundStyle(Theme.red)
            }
            TextField("", text: $text, prompt: Text(placeholder).foregroundColor(Theme.muted), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .foregroundStyle(Theme.text)
                .lineLimit(1...8)
                .focused($isFocused)
                .onSubmit(send)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button { isPickingFile = true } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("附上简历等文件（PDF、Word、文本）")
                Theme.edge.frame(width: 1, height: 14).padding(.leading, 10).padding(.trailing, 12)
                enginePicker
                Spacer()
                sendButton
            }
            .frame(height: 34)
        }
        .padding(.top, 17)
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .padding(.bottom, 13)
        .frame(minHeight: 120)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Theme.field)
                .shadow(color: Color(red: 0.05, green: 0.07, blue: 0.12).opacity(0.055), radius: 8, y: 4)
        )
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.edge, lineWidth: 1))
        // 发出第一句会换成新页面：等旧输入框退场后再要焦点，否则会被它一起带走
        .onAppear { DispatchQueue.main.async { isFocused = true } }
        .task { await chat.detect() }
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: AttachmentReader.types, onCompletion: attach)
    }

    /// 当前 AI；点开列出这台 Mac 上找到的全部接入方式
    private var enginePicker: some View {
        let current = chat.connection
        let isFailed = current.map { chat.failedIDs.contains($0.id) } ?? (chat.connections != nil)
        return Menu {
            ForEach(chat.connections ?? []) { connection in
                Toggle(connection.title, isOn: Binding(
                    get: { connection.id == current?.id },
                    set: { _ in chat.select(connection) }
                ))
            }
            if chat.connections?.isEmpty == true { Text("没有找到 Codex 或 Claude Code") }
            Divider()
            Button("重新检测") { Task { await chat.detect(refresh: true) } }
        } label: {
            HStack(spacing: 7) {
                Circle().fill(isFailed ? Theme.red : Theme.muted).frame(width: 6, height: 6)
                Text(pickerTitle(current, isFailed: isFailed))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.secondary)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(current.map { "\($0.title)，点击切换" } ?? "选择本机 AI")
    }

    private func pickerTitle(_ current: AgentConnection?, isFailed: Bool) -> String {
        guard chat.connections != nil else { return "正在查找本机 AI…" }
        guard let current else { return chat.connections?.isEmpty == true ? "未找到本机 AI" : "请选择 AI" }
        return current.engine.title + (isFailed ? " · 未连接" : "")
    }

    private var sendButton: some View {
        Button(action: isReplying ? onStop : send) {
            Image(systemName: isReplying ? "stop.fill" : "arrow.up")
                .font(.system(size: isReplying ? 12 : 15, weight: .medium))
                .foregroundStyle(isReplying || canSend ? Theme.onBlack : Theme.secondary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(isReplying || canSend ? Theme.black : Theme.track))
                .contentShape(Circle())
        }
        .buttonStyle(SendButtonStyle())
        .disabled(!isReplying && !canSend)
        .help(isReplying ? "停止" : "发送")
    }

    private func send() {
        guard canSend else { return }
        onSend(text.trimmed, attachment)
        text = ""
        attachment = nil
        attachmentError = nil
    }

    /// 读出文件里的文字；读不了就在输入框里说明原因
    private func attach(_ result: Result<URL, Error>) {
        do {
            attachment = try AttachmentReader.read(result.get())
            attachmentError = nil
        } catch {
            attachmentError = error.localizedDescription
        }
        isFocused = true
    }
}

/// 只在按下时变淡；系统的 plain 样式会把禁用状态再淡一层，和设计稿的灰底不符
private struct SendButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// 附件块：文件图标 + 文件名；传了 onRemove 就显示移除按钮
struct AttachmentTile: View {
    let name: String
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text.fill").font(.system(size: 20)).foregroundStyle(Theme.red).frame(width: 22)
            Text(name)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("移除附件")
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 284, height: 54)
        .cardSurface(radius: 10)
    }
}
