import Foundation

/// 外放时麦克风会把面试官的话也录进去，同一句会在两路各出现一次；这里从「我」的话里把它去掉
/// 判断依据是逐词对时间：同一个词几乎同时出现在两路里，就是串音。用户事后复述问题不会被误删
enum EchoFilter {
    /// 两路里同一个词的时间差在这以内算串音
    private static let window = 0.6
    /// 一段里串音词占到这个比例，就整段当作串音；录到的声音不清楚，不可能个个对得上
    private static let density = 0.6

    /// 返回去掉串音后的内容；整句都是串音时返回 nil
    static func clean(_ mine: RecognizedLine, against others: [RecognizedLine]) -> RecognizedLine? {
        let nearby = others.filter { $0.end > mine.start - 2 && $0.start < mine.end + 2 }
        guard !nearby.isEmpty else { return mine }
        // Apple 本地识别没有逐词时间，只能整句比较
        guard !mine.words.isEmpty, nearby.allSatisfy({ !$0.words.isEmpty }) else {
            return isEcho(mine.text, of: nearby.map(\.text).joined(separator: " ")) ? nil : mine
        }
        let theirs = nearby.flatMap(\.words).map { (word: normalize($0.text), start: $0.start) }
        let echoes = mine.words.map { word in
            let text = normalize(word.text)
            return theirs.contains { $0.word == text && abs($0.start - word.start) < window }
        }
        let count = echoes.filter { $0 }.count
        if count == 0 { return mine }
        // 接话接得快，会和串音连成一句：切掉开头和结尾的串音，留下中间
        let head = echoLength(echoes), tail = echoLength(echoes.reversed())
        let kept = Array(mine.words[head..<max(head, mine.words.count - tail)])
        guard let first = kept.first, let last = kept.last else { return nil }
        // 剩下的零星几个词，如果是面试官说话时冒出来的，是没听清的串音；面试官说完之后的，是用户的短回答
        let isMostlyEcho = Double(count) / Double(echoes.count) >= density
        if isMostlyEcho, kept.count < 3, let end = theirs.map(\.start).max(), first.start < end + window { return nil }
        if kept.count == mine.words.count { return mine }
        return RecognizedLine(text: kept.map(\.text).joined(separator: " "), start: first.start, end: last.end, words: kept)
    }

    /// 只看文字判断是不是串音，用于没有时间信息的实时文本；太短的不判断，免得误伤「Okay」
    static func isEcho(_ mine: String, of theirs: String, atLeast ratio: Double = 0.7) -> Bool {
        let words = mine.split(separator: " ").map { normalize(String($0)) }
        guard words.count >= 3 else { return false }
        var rest = theirs.split(separator: " ").map { normalize(String($0)) }
        let matched = words.filter { word in
            guard let index = rest.firstIndex(of: word) else { return false }
            rest.remove(at: index)
            return true
        }
        return Double(matched.count) / Double(words.count) >= ratio
    }

    /// 从开头数，连续属于串音的长度；少于 3 个词可能只是巧合，不切
    private static func echoLength(_ echoes: [Bool]) -> Int {
        // 必须从串音开始数，否则会把紧挨着的用户自己的话也算进去
        guard echoes.first == true else { return 0 }
        var count = 0, length = 0
        for (index, isEcho) in echoes.enumerated() where isEcho {
            count += 1
            if count >= 3, Double(count) / Double(index + 1) >= density { length = index + 1 }
        }
        return length
    }

    private static func normalize(_ word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
