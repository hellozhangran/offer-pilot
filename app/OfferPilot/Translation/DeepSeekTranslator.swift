import Foundation

/// DeepSeek 流式翻译：英文 → 简体中文，边出字边回调
struct DeepSeekTranslator: Sendable {
    let apiKey: String
    let model: String

    private static let endpoint = URL(string: "https://api.deepseek.com/chat/completions")!
    private static let systemPrompt = """
    你是视频面试的同声传译。把面试官说的英文翻译成自然、口语化的简体中文，只输出译文，不加任何解释或引号。
    英文来自语音识别，可能有错词或断句不全，请按面试语境理解后翻译；技术名词、公司名、产品名保留英文。
    """

    /// 翻译一句话；context 是前几句原文（只作参考，不翻译）。onDelta 收到的是目前为止的完整译文
    func translate(
        _ text: String,
        context: [String] = [],
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        var userContent = ""
        if !context.isEmpty {
            userContent += "上文（仅供理解，不要翻译）：\n" + context.joined(separator: "\n") + "\n\n"
        }
        userContent += "需要翻译：\n" + text

        let body: [String: Any] = [
            "model": model,
            "stream": true,
            // 关掉思考模式，首字延迟约 0.3 秒
            "thinking": ["type": "disabled"],
            "temperature": 0.3,
            "messages": [
                ["role": "system", "content": Self.systemPrompt],
                ["role": "user", "content": userContent],
            ],
        ]
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            // 读出错误体，方便定位 Key 错误 / 余额不足等
            var detail = ""
            for try await line in bytes.lines {
                detail += line
                if detail.count > 300 { break }
            }
            throw AudioCaptureError(message: "DeepSeek 请求失败（HTTP \(status)）：\(detail)")
        }

        // SSE：每行 `data: {...}`，取 choices[0].delta.content 累加
        var result = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = line.dropFirst(6)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let content = delta["content"] as? String,
                  !content.isEmpty
            else { continue }
            result += content
            onDelta(result)
        }
        return result.trimmed
    }
}
