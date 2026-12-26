import SwiftUI
import SwiftData

/// 投递看板页：对话里记下的岗位按状态分成 7 列，卡片可拖到其他列改状态
struct BoardView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \JobApplication.createdAt, order: .reverse) private var applications: [JobApplication]

    private static let columnSpacing: CGFloat = 10
    private static let sidePadding: CGFloat = 24
    /// 列宽下限；窗口再窄就横向滚动
    private static let minColumnWidth: CGFloat = 138

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("投递看板")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("\(applications.count) 条记录")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                Spacer()
                Text("拖动卡片更新进度，右键删除")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
            }
            .padding(.top, 24)
            .frame(height: 110)
            .padding(.horizontal, Self.sidePadding)

            columns
        }
    }

    /// 7 列平分宽度，一屏放下
    private var columns: some View {
        GeometryReader { geo in
            let count = CGFloat(ApplicationStatus.allCases.count)
            let available = geo.size.width - Self.sidePadding * 2 - Self.columnSpacing * (count - 1)
            let width = max(Self.minColumnWidth, available / count)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Self.columnSpacing) {
                    ForEach(ApplicationStatus.allCases) { status in
                        BoardColumn(
                            status: status,
                            items: applications.filter { $0.status == status },
                            onDrop: { id in move(id: id, to: status) },
                            onDelete: { context.delete($0) }
                        )
                        .frame(width: width, height: max(0, geo.size.height - 24))
                    }
                }
                .padding(.horizontal, Self.sidePadding)
            }
        }
    }

    /// 拖拽落下：按 id 找到卡片并改状态
    private func move(id: String, to status: ApplicationStatus) -> Bool {
        guard let item = applications.first(where: { $0.id.uuidString == id }) else { return false }
        item.status = status
        return true
    }
}

/// 看板中的一列
private struct BoardColumn: View {
    let status: ApplicationStatus
    let items: [JobApplication]
    let onDrop: (String) -> Bool
    let onDelete: (JobApplication) -> Void
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Circle().fill(status.color).frame(width: 8, height: 8)
                Text(status.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                Text("\(items.count)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 10)
            .frame(height: 40)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(items) { item in
                        BoardCard(item: item)
                            .draggable(item.id.uuidString)
                            .contextMenu {
                                Button("删除", role: .destructive) { onDelete(item) }
                            }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isTargeted ? Theme.track : Theme.lane)
        )
        // 一次只处理第一个拖入的 id
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            return onDrop(id)
        } isTargeted: { isTargeted = $0 }
    }
}

/// 单张岗位卡片：首字母色块 + 公司 + 岗位名（没有就提示待补充）
private struct BoardCard: View {
    let item: JobApplication

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                CompanyAvatar(company: item.company, size: 24, radius: 7)
                Text(item.company)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
            Text(item.displayTitle)
                .font(.system(size: item.title.isEmpty ? 12 : 12.5))
                .foregroundStyle(item.title.isEmpty ? Theme.muted : Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .cardSurface(radius: 10, shadow: true)
    }
}

/// 新增岗位表单
struct AddApplicationSheet: View {
    let onSave: (String, String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var company = ""
    @State private var title = ""
    @State private var url = ""

    var body: some View {
        Form {
            TextField("公司", text: $company)
            TextField("岗位", text: $title)
            TextField("链接（可选）", text: $url)
        }
        .padding()
        .frame(width: 360)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    onSave(company, title, url)
                    dismiss()
                }
                .disabled(company.isEmpty || title.isEmpty)
            }
        }
    }
}
