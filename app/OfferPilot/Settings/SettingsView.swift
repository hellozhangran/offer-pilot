import SwiftUI

/// 设置页：填外部 API Key（DeepSeek 翻译 / Deepgram 识别），保存到本地配置文件，可一键测试翻译
struct SettingsView: View {
    @Bindable private var store = ConfigStore.shared
    @State private var status: String?
    @State private var statusIsError = false
    @State private var testing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "设置", subtitle: "Key 只保存在本机：~/Library/Application Support/OfferPilot/config.json")

                Card(title: "翻译 · DeepSeek") {
                    Field(title: "API Key", caption: "把面试官的英文翻成中文。platform.deepseek.com 获取") {
                        SecureField("sk-...", text: $store.config.deepseekKey)
                    }
                    Field(title: "模型", caption: "默认 deepseek-flash（关闭思考模式，首字约 0.3 秒）") {
                        TextField("deepseek-flash", text: $store.config.deepseekModel)
                    }
                }

                Card(title: "语音识别 · Deepgram（可选）") {
                    Field(title: "API Key", caption: "填了就用 Deepgram 云端流式识别（更准、断句更好）；不填用 Apple 本地识别。console.deepgram.com 注册即有免费额度") {
                        SecureField("Deepgram API Key", text: $store.config.deepgramKey)
                    }
                }

                HStack(spacing: 10) {
                    Button("保存", action: save)
                        .buttonStyle(PrimaryButtonStyle())
                    Button(testing ? "测试中…" : "测试翻译") { Task { await testTranslation() } }
                        .buttonStyle(OutlineButtonStyle())
                        .disabled(testing)
                }
                if let status {
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundStyle(statusIsError ? .red : .secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(.top, 56)
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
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

/// 设置项：标题 + 输入框 + 说明
private struct Field<Input: View>: View {
    let title: String
    let caption: String
    @ViewBuilder let input: Input

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .medium))
            input.textFieldStyle(.roundedBorder)
            Text(caption)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
