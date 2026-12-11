import SwiftUI

/// 工程列表（ui.md §1）。
///
/// 列出最近的工程包，可打开或删除；没有工程时显示空状态。
struct ProjectListView: View {

    @Environment(\.designTokens) private var tokens
    @State private var model: ProjectListModel

    init(model: ProjectListModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.m) {
            HStack {
                Text("最近工程")
                    .font(.system(size: tokens.type.title, weight: .semibold))
                    .foregroundStyle(tokens.palette.textPrimary)
                Spacer(minLength: 0)
                Text("\(model.projects.count) 个")
                    .font(.system(size: tokens.type.caption))
                    .foregroundStyle(tokens.palette.textWeak)
            }

            if model.isEmpty {
                EmptyStateView(
                    systemImage: "film.stack",
                    title: "还没有录过内容",
                    message: "录完一条之后，工程会出现在这里",
                    actionTitle: "开始第一次录制",
                    action: {}
                )
            } else {
                VStack(spacing: tokens.spacing.xs) {
                    ForEach(model.projects) { project in
                        row(project)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(tokens.spacing.panelPadding)
        .frame(width: tokens.metrics.projectListWidth, alignment: .leading)
        .background(tokens.palette.windowBackground)
    }

    private func row(_ project: ProjectSummary) -> some View {
        Card {
            HStack(spacing: tokens.spacing.s) {
                VStack(alignment: .leading, spacing: tokens.spacing.xxs) {
                    Text(project.name)
                        .font(.system(size: tokens.type.body, weight: .semibold))
                        .foregroundStyle(tokens.palette.textPrimary)
                    Text("\(Timecode.duration(us: project.durationUs)) · \(project.trackCount) 条轨道 · \(Timecode.readableTimestamp(project.createdAt))")
                        .font(.system(size: tokens.type.caption))
                        .foregroundStyle(tokens.palette.textSecondary)
                        .lineSpacing(tokens.type.bodyLineSpacing)
                }
                Spacer(minLength: 0)
                StatusBadge(
                    text: project.state == .ready ? "可编辑" : "录制中断",
                    color: project.state == .ready ? tokens.palette.success : tokens.palette.warning
                )
                Button {
                    self.model.remove(project.id)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(tokens.palette.textWeak)
                }
                .buttonStyle(.plain)
                .help("删除工程")
            }
        }
    }
}
