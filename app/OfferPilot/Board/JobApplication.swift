import Foundation
import SwiftData

/// 投递状态，对应看板的列（顺序即列顺序）
enum ApplicationStatus: String, Codable, CaseIterable, Identifiable {
    case wishlist, applied, assessment, interview1, interview2, offer, rejected

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wishlist: return "待投"
        case .applied: return "已投"
        case .assessment: return "OA"
        case .interview1: return "一面"
        case .interview2: return "二面"
        case .offer: return "Offer"
        case .rejected: return "拒"
        }
    }
}

/// 一条岗位投递记录
@Model
final class JobApplication {
    var id: UUID
    var company: String
    var title: String
    var jobURL: String
    var notes: String
    // 枚举存原始字符串，避免 SwiftData 谓词对枚举支持不稳
    var statusRaw: String
    var createdAt: Date
    var updatedAt: Date
    /// 投递日期，来自对话里的「昨天投了」等说法
    var appliedAt: Date?
    /// 最初记下这条的对话，跨对话更新时用来标明来源
    var sourceConversationID: UUID?

    init(company: String, title: String, jobURL: String = "", status: ApplicationStatus = .wishlist) {
        self.id = UUID()
        self.company = company
        self.title = title
        self.jobURL = jobURL
        self.notes = ""
        self.statusRaw = status.rawValue
        self.createdAt = .now
        self.updatedAt = .now
    }

    /// 界面上显示的岗位名；对话里没提到岗位时先留空，提示待补充
    var displayTitle: String { title.isEmpty ? "岗位名待补充" : title }

    var status: ApplicationStatus {
        get { ApplicationStatus(rawValue: statusRaw) ?? .wishlist }
        set {
            statusRaw = newValue.rawValue
            updatedAt = .now
        }
    }
}
