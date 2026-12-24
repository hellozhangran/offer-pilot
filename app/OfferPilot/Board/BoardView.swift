import SwiftUI
import SwiftData

/// 投递看板页：标题 + 按状态分列的看板，卡片可拖到其他列改状态
struct BoardView: View {
    let onAdd: () -> Void
    @Environment(\.modelContext) private var context
    @Query(sort: \JobApplication.createdAt, order: .reverse) private var applications: [JobApplication]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: "投递看板", subtitle: "共 \(applications.count) 个岗位")
                .padding(.horizontal, 40)

            if applications.isEmpty {
                EmptyStateView(icon: "tray", message: "还没有投递记录", actionTitle: "新增岗位", action: onAdd)
                    .padding(.top, 80)
                Spacer()
            } else {
                columns
            }
        }
        .padding(.top, 56)
    }

    /// 横向滚动的状态列
    private var columns: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(ApplicationStatus.allCases) { status in
                    BoardColumn(
                        status: status,
                        items: applications.filter { $0.status == status },
                        onDrop: { id in move(id: id, to: status) },
                        onDelete: { context.delete($0) }
                    )
                }
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 24)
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(status.title).font(.system(size: 13, weight: .semibold))
                Text("\(items.count)").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)

            ForEach(items) { item in
                BoardCard(item: item)
                    .draggable(item.id.uuidString)
                    .contextMenu {
                        Button("删除", role: .destructive) { onDelete(item) }
                    }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 220)
        .frame(minHeight: 420, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isTargeted ? Theme.selected : Theme.column)
        )
        // 一次只处理第一个拖入的 id
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            return onDrop(id)
        } isTargeted: { isTargeted = $0 }
    }
}

/// 单张岗位卡片：白底细边框，无阴影
private struct BoardCard: View {
    let item: JobApplication

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.company).font(.system(size: 13, weight: .semibold))
            Text(item.title).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.content))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.border, lineWidth: 1)
        )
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
