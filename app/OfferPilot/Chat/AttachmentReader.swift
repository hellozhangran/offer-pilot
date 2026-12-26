import AppKit
import PDFKit
import UniformTypeIdentifiers

/// 用户附上的文件；只保留文件名和提取出的文字，不保存原文件
struct Attachment {
    let name: String
    let text: String
}

enum AttachmentError: LocalizedError {
    case unreadable(String)
    case empty(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "打不开「\(name)」，请换成 PDF、Word 或文本文件。"
        case .empty(let name): return "「\(name)」里没有可读的文字，扫描件或图片版 PDF 暂时读不了。"
        }
    }
}

/// 从简历等文件里提取文字
enum AttachmentReader {
    static let types: [UTType] = [.pdf, .plainText, .rtf] + ["docx", "doc", "md"].compactMap { UTType(filenameExtension: $0) }
    /// 够放下多页简历，又不至于把对话撑爆
    private static let maxLength = 30_000

    static func read(_ url: URL) throws -> Attachment {
        let name = url.lastPathComponent
        let content: String?
        if url.pathExtension.lowercased() == "pdf" {
            content = PDFDocument(url: url)?.string
        } else if ["docx", "doc", "rtf"].contains(url.pathExtension.lowercased()) {
            content = try? NSAttributedString(url: url, options: [:], documentAttributes: nil).string
        } else {
            content = try? String(contentsOf: url, encoding: .utf8)
        }
        guard let content else { throw AttachmentError.unreadable(name) }
        guard !content.trimmed.isEmpty else { throw AttachmentError.empty(name) }
        return Attachment(name: name, text: String(content.trimmed.prefix(maxLength)))
    }
}
