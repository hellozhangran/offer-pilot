import Foundation

/// 只够读 Codex 配置的精简 TOML 解析：字符串、内联表、嵌套表；数组、数字等保留原文
enum TOMLValue {
    case string(String)
    case raw(String)
    case table([String: TOMLValue])

    subscript(key: String) -> TOMLValue? {
        if case .table(let entries) = self { return entries[key] }
        return nil
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// 逐层合并，同名的以 other 为准
    func merging(_ other: TOMLValue) -> TOMLValue {
        guard case .table(let own) = self, case .table(let others) = other else { return other }
        return .table(own.merging(others) { $0.merging($1) })
    }

    /// 写回一行 TOML，用作命令行参数
    var inline: String {
        switch self {
        case .raw(let text): return text
        case .string(let value): return Self.quoted(value)
        case .table(let entries):
            return "{" + entries.sorted { $0.key < $1.key }.map { "\(Self.quoted($0.key))=\($0.value.inline)" }.joined(separator: ",") + "}"
        }
    }

    static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            default: result += scalar.value < 0x20 ? String(format: "\\u%04X", scalar.value) : String(scalar)
            }
        }
        return result + "\""
    }
}

struct TOMLReader {
    private let characters: [Character]
    private var index = 0

    private init(_ text: String) { characters = Array(text.replacingOccurrences(of: "\r\n", with: "\n")) }

    /// 遇到看不懂的行就跳过，尽量读出其余部分
    static func parse(_ text: String) -> TOMLValue {
        var reader = TOMLReader(text)
        var root: [String: TOMLValue] = [:]
        var prefix: [String] = []
        while reader.skipToContent() {
            if reader.current == "[" {
                reader.index += 1
                // [[数组表]] 这里用不到，挪到一个不会被读取的名字下
                let isArray = reader.current == "["
                if isArray { reader.index += 1 }
                prefix = (isArray ? ["[[]]"] : []) + reader.keyPath()
                reader.skipLine()
            } else {
                let path = reader.keyPath()
                if !path.isEmpty, reader.current == "=" {
                    reader.index += 1
                    insert(reader.value(), at: (prefix + path)[...], into: &root)
                }
                reader.skipLine()
            }
        }
        return .table(root)
    }

    private static func insert(_ value: TOMLValue, at path: ArraySlice<String>, into table: inout [String: TOMLValue]) {
        guard let key = path.first else { return }
        if path.count == 1 {
            table[key] = value
        } else {
            var child: [String: TOMLValue] = [:]
            if case .table(let existing)? = table[key] { child = existing }
            insert(value, at: path.dropFirst(), into: &child)
            table[key] = .table(child)
        }
    }

    private var current: Character? { index < characters.count ? characters[index] : nil }

    private mutating func skipSpaces() { while current == " " || current == "\t" { index += 1 } }
    private mutating func skipLine() {
        while let character = current, character != "\n" { _ = character; index += 1 }
    }

    /// 跳过空白、换行和注释，停在下一处内容；到末尾返回 false
    private mutating func skipToContent() -> Bool {
        while let character = current {
            if character == "#" { skipLine() } else if character.isWhitespace { index += 1 } else { return true }
        }
        return false
    }

    /// a.b."c.d" → [a, b, c.d]
    private mutating func keyPath() -> [String] {
        var path: [String] = []
        while true {
            skipSpaces()
            if current == "\"" || current == "'" {
                path.append(quotedString())
            } else {
                var key = ""
                while let character = current, character.isLetter || character.isNumber || character == "_" || character == "-" {
                    key.append(character)
                    index += 1
                }
                if key.isEmpty { return path }
                path.append(key)
            }
            skipSpaces()
            guard current == "." else { return path }
            index += 1
        }
    }

    private mutating func value() -> TOMLValue {
        skipSpaces()
        switch current {
        case "\"", "'": return .string(quotedString())
        case "{": return inlineTable()
        case "[": return .raw(bracketed())
        default:
            var text = ""
            while let character = current, !",}]#\n".contains(character) { text.append(character); index += 1 }
            return .raw(text.trimmed)
        }
    }

    private mutating func inlineTable() -> TOMLValue {
        var entries: [String: TOMLValue] = [:]
        index += 1
        while skipToContent(), current != "}" {
            let start = index
            let path = keyPath()
            if !path.isEmpty, current == "=" {
                index += 1
                Self.insert(value(), at: path[...], into: &entries)
            }
            _ = skipToContent()
            if current == "," { index += 1 }
            // 语法有误时至少前进一格，避免死循环
            if index == start { index += 1 }
        }
        index += 1
        return .table(entries)
    }

    /// 整个数组原样取出，跳过字符串里的括号
    private mutating func bracketed() -> String {
        let start = index
        var depth = 0
        while let character = current {
            if character == "\"" || character == "'" { _ = quotedString(); continue }
            if character == "#" { skipLine(); continue }
            index += 1
            if character == "[" { depth += 1 }
            if character == "]" { depth -= 1; if depth == 0 { break } }
        }
        return String(characters[start..<min(index, characters.count)])
    }

    /// 单双引号及三引号字符串；单引号里不转义
    private mutating func quotedString() -> String {
        guard let quote = current else { return "" }
        let isMultiline = index + 2 < characters.count && characters[index + 1] == quote && characters[index + 2] == quote
        index += isMultiline ? 3 : 1
        if isMultiline, current == "\n" { index += 1 }
        var result = ""
        while let character = current {
            if character == quote {
                if !isMultiline { index += 1; break }
                if index + 2 < characters.count, characters[index + 1] == quote, characters[index + 2] == quote { index += 3; break }
            }
            if !isMultiline, character == "\n" { break }
            index += 1
            guard character == "\\", quote == "\"", let escaped = current else { result.append(character); continue }
            index += 1
            switch escaped {
            case "n": result.append("\n")
            case "t": result.append("\t")
            case "r": result.append("\r")
            case "u", "U":
                let length = escaped == "u" ? 4 : 8
                let hex = String(characters[index..<min(index + length, characters.count)])
                index = min(index + length, characters.count)
                if let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) { result.unicodeScalars.append(scalar) }
            default: result.append(escaped)
            }
        }
        return result
    }
}
