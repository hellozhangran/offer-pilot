import Foundation

/// 用户发来的链接及抓到的正文；没打开时 content 为 nil
struct JobPage {
    let url: String
    let content: String?
}

/// 抓招聘页面的文字。由 App 自己抓，AI 就不需要任何联网或本机权限
enum JobPageFetcher {
    private static let maxLinks = 3
    private static let maxLength = 8_000

    /// 找出文字里的网址并同时抓取
    static func pages(in text: String) async -> [JobPage] {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        let urls = matches.compactMap(\.url).filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }.prefix(maxLinks)
        return await withTaskGroup(of: (Int, JobPage).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask { (index, JobPage(url: url.absoluteString, content: await fetch(url))) }
            }
            var pages: [(Int, JobPage)] = []
            for await page in group { pages.append(page) }
            return pages.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func fetch(_ url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.mimeType?.contains("html") ?? true else { return nil }
        return extract(from: String(decoding: data, as: UTF8.self))
    }

    /// 从 HTML 里取有用的文字：网页标题 + 结构化岗位数据（JSON-LD）+ 正文
    static func extract(from html: String) -> String? {
        var parts: [String] = []
        if let title = firstMatch("<title[^>]*>(.*?)</title>", in: html) { parts.append("网页标题：" + plain(title)) }
        // 很多招聘网站会放 JobPosting 结构化数据，公司和岗位名最准
        for json in matches("<script[^>]*application/ld\\+json[^>]*>(.*?)</script>", in: html) where json.contains("JobPosting") {
            parts.append("岗位数据：" + String(plain(json).prefix(maxLength / 2)))
        }
        let body = plain(replace("<(script|style|noscript|svg|head)[^>]*>.*?</\\1>", in: html, with: " "))
        if !body.isEmpty { parts.append("正文：" + body) }
        let text = parts.joined(separator: "\n")
        return text.isEmpty ? nil : String(text.prefix(maxLength))
    }

    /// 去标签、解常见转义、压缩空白
    private static func plain(_ html: String) -> String {
        var text = html
        // 结构化数据里的描述常是转义过的 HTML，先还原再去标签
        for (entity, value) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        text = replace("<[^>]+>", in: text, with: " ")
        return replace("\\s+", in: text, with: " ").trimmed
    }

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static func replace(_ pattern: String, in text: String, with value: String) -> String {
        regex(pattern)?.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: value) ?? text
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        (regex(pattern)?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [])
            .compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? { matches(pattern, in: text).first }
}
