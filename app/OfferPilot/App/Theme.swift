import SwiftUI
import AppKit

/// 全局配色，自动适配深色模式
enum Theme {
    // 背景
    static let paper = dynamic(light: 0xFFFFFF, dark: 0x1B1C20)
    static let side = dynamic(light: 0xF1F2F5, dark: 0x151619)
    static let selected = dynamic(light: 0xFFFFFF, dark: 0x303237)
    static let hover = dynamic(light: 0xE8E9ED, dark: 0x232429)
    static let lane = dynamic(light: 0xF5F6F8, dark: 0x23252A)
    static let card = dynamic(light: 0xFFFFFF, dark: 0x2D3036)
    static let group = dynamic(light: 0xF7F8FA, dark: 0x23252A)
    static let field = dynamic(light: 0xFFFFFF, dark: 0x202126)
    static let track = dynamic(light: 0xE0E3E9, dark: 0x454852)
    static let alert = dynamic(light: 0xFFF0EC, dark: 0x3A2522)

    // 线条
    static let line = dynamic(light: 0xE6E7EB, dark: 0x34373D)
    static let edge = dynamic(light: 0xDBDDE3, dark: 0x44464D)

    // 文字
    static let text = dynamic(light: 0x1C1D21, dark: 0xF5F5F7)
    static let secondary = dynamic(light: 0x5E616B, dark: 0xB9BCC6)
    static let muted = dynamic(light: 0x747782, dark: 0xA1A4AE)

    // 主按钮：浅色黑底白字，深色反过来
    static let black = dynamic(light: 0x202125, dark: 0xF4F5F7)
    static let onBlack = dynamic(light: 0xFFFFFF, dark: 0x1D1E21)

    // 语义色
    static let red = dynamic(light: 0xBB321C, dark: 0xFF9C88)
    static let green = dynamic(light: 0x168263, dark: 0x60D4AA)
    static let greenFill = dynamic(light: 0xDEF3EB, dark: 0x1D483E)
    static let blue = dynamic(light: 0x3869AB, dark: 0x99BFF5)
    static let blueFill = dynamic(light: 0xE8F0FD, dark: 0x253955)
    static let orange = dynamic(light: 0xD8973D, dark: 0xE3AD63)
    static let recording = dynamic(light: 0xEB5149, dark: 0xFF6960)

    // 面试记录：小浮条、异常提示、识别没把握的词
    static let stripFill = dynamic(light: 0xFFFFFF, dark: 0x24262C)
    static let stripEdge = dynamic(light: 0xD2D5DC, dark: 0x575B67)
    static let warningFill = dynamic(light: 0xFFE69A, dark: 0xFFE69A)
    static let warningEdge = dynamic(light: 0xDAAA44, dark: 0xDAAA44)
    static let warningText = dynamic(light: 0x5C3B00, dark: 0x5C3B00)
    static let unsureText = dynamic(light: 0xA75A04, dark: 0xF3C477)
    static let unsureFill = dynamic(light: 0xFFF3D8, dark: 0x463624)

    /// 公司首字母色块的配色（底色、字色）
    private static let avatars: [(Color, Color)] = [
        (dynamic(light: 0xFDEAE4, dark: 0x54302A), dynamic(light: 0xBB321C, dark: 0xFF9C88)),
        (dynamic(light: 0xF0ECFA, dark: 0x473C65), dynamic(light: 0x8B77C5, dark: 0xAC95EA)),
        (dynamic(light: 0xDEF3EB, dark: 0x1D483E), dynamic(light: 0x168263, dark: 0x60D4AA)),
        (dynamic(light: 0xE5F0FE, dark: 0x243E5C), dynamic(light: 0x5285CC, dark: 0x77A3E1)),
        (dynamic(light: 0xECEDF1, dark: 0x3C3F47), dynamic(light: 0x5E616B, dark: 0xB9BCC6)),
    ]

    /// 按公司名固定选一组颜色；不用 hashValue，它每次启动都会变
    static func avatar(for company: String) -> (background: Color, foreground: Color) {
        let sum = company.lowercased().unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return avatars[sum % avatars.count]
    }

    /// 按当前外观（浅色/深色）返回对应颜色
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension ApplicationStatus {
    /// 状态圆点颜色
    var color: Color {
        switch self {
        case .wishlist: return Theme.dynamic(light: 0x9096A2, dark: 0xA1A8B3)
        case .applied: return Theme.dynamic(light: 0x5285CC, dark: 0x77A3E1)
        case .assessment: return Theme.orange
        case .interview1: return Theme.dynamic(light: 0x8B77C5, dark: 0xAC95EA)
        case .interview2: return Theme.dynamic(light: 0x5578A5, dark: 0x86ADD3)
        case .offer: return Theme.dynamic(light: 0x289671, dark: 0x5AC59F)
        case .rejected: return Theme.dynamic(light: 0xC77A76, dark: 0xD7928A)
        }
    }
}

private extension NSColor {
    /// 0xRRGGBB 转 NSColor
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
