import SwiftUI

/// 主按钮：黑底白字（深色模式反色），默认高 36
struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 36
    var horizontalPadding: CGFloat = 18
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.onBlack)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.black))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.75 : isEnabled ? 1 : 0.4)
    }
}

/// 次按钮：白底细描边
struct OutlineButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 22
    var fill = Theme.field
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, horizontalPadding)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(configuration.isPressed ? Theme.hover : fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.edge, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// 公司首字母色块
struct CompanyAvatar: View {
    let company: String
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        let colors = Theme.avatar(for: company)
        Text(company.prefix(1).uppercased())
            .font(.system(size: size >= 32 ? 14 : 13, weight: .bold))
            .foregroundStyle(colors.foreground)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(colors.background))
    }
}

/// 状态圆点 + 状态名
struct StatusLabel: View {
    let status: ApplicationStatus
    /// 状态变更里的旧状态用灰色字
    var dimmed = false

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(status.color).frame(width: 7, height: 7)
            Text(status.title)
                .font(.system(size: 13, weight: dimmed ? .regular : .medium))
                .foregroundStyle(dimmed ? Theme.secondary : Theme.text)
        }
    }
}

extension View {
    /// 白卡片：底色 + 1pt 内描边，可带一层很浅的阴影
    func cardSurface(radius: CGFloat, shadow: Bool = false) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Theme.card)
                .shadow(color: shadow ? Color(red: 0.04, green: 0.06, blue: 0.12).opacity(0.065) : .clear, radius: 1.5, y: 1)
        )
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    /// 浅灰分组底
    func groupSurface(radius: CGFloat = 14) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.group))
    }
}

/// 红色提示条
struct AlertBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12))
            Text(message)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .foregroundStyle(Theme.red)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.alert))
    }
}
