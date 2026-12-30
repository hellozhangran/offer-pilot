import Foundation
import Observation

/// 文稿里的一句话；时间是它在整场面试里的位置，录音文件也按这个时间对齐
struct TranscriptLine: Codable, Identifiable, Equatable {
    enum Speaker: String, Codable {
        case interviewer, me
        var title: String { self == .me ? "我" : "面试官" }
    }

    var id = UUID()
    let speaker: Speaker
    var start: TimeInterval
    var end: TimeInterval
    var text: String
    /// 实时字幕模式下的中文译文
    var chinese: String?
    /// 识别没把握的词在 text 里的位置（按字符数）
    var unsure: [Range<Int>] = []

    /// 低于这个把握就标出来让用户确认
    private static let confidence = 0.5

    init(speaker: Speaker, line: RecognizedLine) {
        self.speaker = speaker
        start = line.start
        end = line.end
        text = line.text
        // 按顺序在原文里找到每个没把握的词
        var from = text.startIndex
        for word in line.words {
            guard let range = text.range(of: word.text, range: from..<text.endIndex) else { continue }
            from = range.upperBound
            if word.confidence < Self.confidence {
                let lower = text.distance(from: text.startIndex, to: range.lowerBound)
                unsure.append(lower..<lower + word.text.count)
            }
        }
    }
}

/// 一场面试记录，存成录音文件夹里的 interview.json
struct InterviewRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    /// 录音文件夹名
    let folder: String
    let startedAt: Date
    var duration: TimeInterval = 0
    /// 关联的看板岗位；岗位以后被删了，仍按当时的名字显示
    var job: JobReference?
    var lines: [TranscriptLine] = []
    /// 复盘用的对话
    var reviewID: UUID?

    /// 列表和标题里的名字；没关联岗位就按日期叫
    var title: String { job?.company ?? "\(dayText)的面试" }
    var dayText: String {
        let day = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: startedAt)
        return "\(day.month!) 月 \(day.day!) 日"
    }

    /// 把同一个人紧挨着的几句并成一段：识别按停顿断句，想一下再说就会断开，读起来太碎
    static func merged(_ lines: [TranscriptLine]) -> [TranscriptLine] {
        lines.sorted { $0.start < $1.start }.reduce(into: []) { result, line in
            guard var last = result.last, last.speaker == line.speaker, line.start - last.end < 2,
                  last.text.count + line.text.count < 400 else { return result.append(line) }
            let offset = last.text.count + 1
            last.text += " " + line.text
            last.end = max(last.end, line.end)
            last.unsure += line.unsure.map { $0.lowerBound + offset..<$0.upperBound + offset }
            if let chinese = line.chinese { last.chinese = (last.chinese ?? "") + chinese }
            result[result.count - 1] = last
        }
    }
}

/// 面试对应的岗位
struct JobReference: Codable, Equatable {
    let id: UUID
    let company: String
    let title: String

    init(_ job: JobApplication) {
        id = job.id
        company = job.company
        title = job.title
    }

    /// 「公司 · 岗位」，没有岗位名就只有公司
    var text: String { title.isEmpty ? company : "\(company) · \(title)" }
}

/// 面试记录的读写。每场一个文件夹：interview.json（数据）+ transcript.md（给人看的文稿）+ 两路录音
@MainActor
@Observable
final class InterviewStore {
    static let shared = InterviewStore()

    /// 按时间倒序
    private(set) var records: [InterviewRecord] = []

    static let root = URL.applicationSupportDirectory.appendingPathComponent("OfferPilot/Recordings", isDirectory: true)

    private init() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        records = folders.compactMap { folder in
            (try? Data(contentsOf: folder.appendingPathComponent("interview.json")))
                .flatMap { try? JSONDecoder().decode(InterviewRecord.self, from: $0) }
        }.sorted { $0.startedAt > $1.startedAt }
    }

    func record(_ id: UUID?) -> InterviewRecord? { records.first { $0.id == id } }
    /// 这个对话复盘的是哪场面试
    func record(reviewedIn conversation: UUID) -> InterviewRecord? { records.first { $0.reviewID == conversation } }

    static func folder(of record: InterviewRecord) -> URL { root.appendingPathComponent(record.folder, isDirectory: true) }

    /// 会议声音和麦克风两路录音，存在哪个就返回哪个
    static func recordings(of record: InterviewRecord) -> [URL] {
        ["meeting", "mic"].compactMap { name in
            ["m4a", "wav"].map { folder(of: record).appendingPathComponent("\(name).\($0)") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    /// 新建一场记录的文件夹
    static func makeFolder() throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let folder = root.appendingPathComponent(formatter.string(from: .now), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// 写盘；listed 为 false 时只存文件，还在录的那场先不进列表
    func save(_ record: InterviewRecord, listed: Bool = true) throws {
        let folder = Self.folder(of: record)
        try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("interview.json"), options: .atomic)
        try Self.document(record).write(to: folder.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
        guard listed else { return }
        records.removeAll { $0.id == record.id }
        records.append(record)
        records.sort { $0.startedAt > $1.startedAt }
    }

    /// 改一条记录并写盘
    func update(_ id: UUID, _ change: (inout InterviewRecord) -> Void) {
        guard var record = record(id) else { return }
        change(&record)
        try? save(record)
    }

    /// 删除一场记录：录音和文稿移到废纸篓，删错了还能找回
    func delete(_ id: UUID) throws {
        guard let record = record(id) else { return }
        try FileManager.default.trashItem(at: Self.folder(of: record), resultingItemURL: nil)
        records.removeAll { $0.id == id }
    }

    /// 给人看的文稿
    private static func document(_ record: InterviewRecord) -> String {
        record.lines.map { line in
            "**[\(line.start.clockText)] \(line.speaker.title)** \(line.text)\n" + (line.chinese.map { "> \($0)\n" } ?? "")
        }.joined(separator: "\n")
    }
}

extension TimeInterval {
    /// 08:24，满一小时是 1:02:03
    var clockText: String {
        let total = Int(self), hours = total / 3600
        let rest = String(format: "%02d:%02d", total % 3600 / 60, total % 60)
        return hours > 0 ? "\(hours):\(rest)" : rest
    }
}
