import SwiftUI
import AppKit

/// 全局配色：参照 DeepSeek 桌面端的浅灰蓝侧栏 + 白色内容区，自动适配深色模式
enum Theme {
    static let sidebar = dynamic(light: 0xEEEFF3, dark: 0x1F2023)
    static let selected = dynamic(light: 0xE0E1E6, dark: 0x313237)
    static let hover = dynamic(light: 0xE7E8EC, dark: 0x2A2B2F)
    static let content = dynamic(light: 0xFFFFFF, dark: 0x1A1A1C)
    static let column = dynamic(light: 0xF6F6F8, dark: 0x252528)
    static let border = dynamic(light: 0xE4E5E9, dark: 0x36373C)

    /// 按当前外观（浅色/深色）返回对应颜色
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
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
