import SwiftUI

/// 设置页：填外部 API Key（DeepSeek 翻译 / Deepgram 识别），保存到本地配置文件，可一键测试翻译
struct SettingsView: View {
    @Bindable private var store = ConfigStore.shared
    @State private var status: String?
    @State private var statusIsError = false
    @State private var testing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("设置").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text)
                    Spacer()
                    Label("密钥仅保存在这台 Mac 上", systemImage: "lock")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                }
                .frame(height: 36)
                .padding(.bottom, 30)

                group("字幕翻译", provider: "DeepSeek", caption: "在 platform.deepseek.com 获取密钥。") {
                    SettingField(title: "API Key") {
                        SecureField("sk-...", text: $store.config.deepseekKey)
                    }
                    SettingField(title: "模型") {
                        TextField("deepseek-flash", text: $store.config.deepseekModel)
                    }
                }
                .padding(.bottom, 30)

                group("语音识别", provider: "Deepgram", caption: "留空时使用 Apple 本地识别。可在 console.deepgram.com 获取密钥。") {
                    SettingField(title: "API Key") {
                        SecureField("选填", text: $store.config.deepgramKey)
                    }
                }
                .padding(.bottom, 28)

                HStack(spacing: 10) {
                    if let status {
                        Text(status)
                            .font(.system(size: 13))
                            .foregroundStyle(statusIsError ? Theme.red : Theme.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button(testing ? "测试中…" : "测试翻译") { Task { await testTranslation() } }
                        .buttonStyle(OutlineButtonStyle())
                        .disabled(testing)
                    Button("保存", action: save)
                        .buttonStyle(PrimaryButtonStyle(horizontalPadding: 28))
                }
            }
            .frame(maxWidth: 720)
            .padding(.top, 52)
            .padding(.horizontal, 32)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }

    /// 一组设置：标题 + 服务商 + 浅灰分组，说明文字和输入框左对齐
    private func group<Content: View>(
        _ title: String, provider: String, caption: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                Text(provider).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondary)
            }
            VStack(alignment: .leading, spacing: 14) {
                content()
                Text(caption)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .padding(.leading, SettingFieldLayout.titleWidth)
            }
            .padding(22)
            .groupSurface()
        }
    }

    /// 写入配置文件；下次「开始字幕」时生效
    private func save() {
        do {
            try store.save()
            show("已保存，下次开始字幕时生效", isError: false)
        } catch {
            show("保存失败：\(error.localizedDescription)", isError: true)
        }
    }

    /// 用当前填写的 Key 翻译一句示例，显示耗时
    private func testTranslation() async {
        guard store.hasDeepSeek else {
            show("先填 DeepSeek API Key", isError: true)
            return
        }
        testing = true
        defer { testing = false }
        let translator = DeepSeekTranslator(
            apiKey: store.config.deepseekKey.trimmed,
            model: store.config.deepseekModel.trimmed
        )
        let start = Date()
        do {
            let result = try await translator.translate("Can you walk me through a project you're most proud of?") { _ in }
            show(String(format: "✅ %.2f 秒：%@", Date().timeIntervalSince(start), result), isError: false)
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    private func show(_ message: String, isError: Bool) {
        status = message
        statusIsError = isError
    }
}

private enum SettingFieldLayout {
    /// 左侧标题列宽，说明文字按它缩进
    static let titleWidth: CGFloat = 142
}

/// 设置项：左标题 + 右输入框
private struct SettingField<Input: View>: View {
    let title: String
    @ViewBuilder let input: Input

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(width: SettingFieldLayout.titleWidth, alignment: .leading)
            input
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .padding(.horizontal, 13)
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.edge, lineWidth: 1))
        }
    }
}
