import SwiftUI

/// 剪辑台内置「AI 提案审阅抽屉」：可视化展示双指纹状态、红黄绿风险项、逐条勾选并支持点击跳帧预览。
struct ProposalReviewSheet: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.designTokens) private var tokens
    let model: ProposalReviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar
            Divider()

            if let message = model.statusMessage {
                Label(message, systemImage: model.isStatusError ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(model.isStatusError ? Color.red : Color.green)
            }

            if let active = model.selectedProposal {
                proposalDetailView(active)
            } else {
                ContentUnavailableView {
                    Label("暂无待审阅 AI 提案", systemImage: "doc.text.magnifyingglass")
                } description: {
                    Text("通过 focuscut-cli plan --submit 或 scan-pii --out 生成的提案会显示在这里，也可直接导入 JSON 提案文件。")
                } actions: {
                    Button("导入提案 JSON…", systemImage: "square.and.arrow.down") {
                        model.onImportProposalFile?()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            footerBar
        }
        .padding(18)
        .frame(minWidth: 660, idealWidth: 720, minHeight: 500, idealHeight: 560)
        .onAppear {
            model.clearStatus()
            model.onRefresh?()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Label("AI 提案审阅", systemImage: "checklist")
                .font(.title3.weight(.semibold))

            if model.proposals.count > 1 {
                Picker("选择提案", selection: Bindable(model).selectedProposalID) {
                    ForEach(model.proposals) { item in
                        Text("\(item.id) · \(item.proposal.summary)")
                            .lineLimit(1)
                            .tag(Optional(item.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
            }

            Spacer()

            Button("导入 JSON…", systemImage: "square.and.arrow.down") {
                model.onImportProposalFile?()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("刷新", systemImage: "arrow.clockwise") {
                model.onRefresh?()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func proposalDetailView(_ active: ProposalReviewModel.PendingProposal) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                summaryBanner(active)

                if !active.proposal.cuts.isEmpty {
                    cutsSection(active)
                }

                if !active.proposal.replacements.isEmpty {
                    replacementsSection(active)
                }

                if let redactions = active.proposal.redactions, !redactions.isEmpty {
                    redactionsSection(active, regions: redactions)
                }

                if let zooms = active.proposal.zooms, !zooms.isEmpty {
                    Card(padding: 12) {
                        Toggle(isOn: Binding(
                            get: { active.includeZooms },
                            set: { model.setIncludeZooms(proposalID: active.id, included: $0) }
                        )) {
                            Label("应用缩放轨迹更新（共 \(zooms.count) 处缩放）", systemImage: "plus.magnifyingglass")
                                .font(.callout.weight(.medium))
                        }
                    }
                }
            }
        }
    }

    private func summaryBanner(_ active: ProposalReviewModel.PendingProposal) -> some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(active.proposal.summary.isEmpty ? active.id : active.proposal.summary)
                        .font(.headline)
                    Spacer()
                    Label(
                        active.report.fingerprintMatched ? "双指纹匹配" : "指纹已过期",
                        systemImage: active.report.fingerprintMatched ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active.report.fingerprintMatched ? Color.green : Color.red)
                }

                if !active.report.errors.isEmpty {
                    ForEach(active.report.errors, id: \.self) { err in
                        Text("错误：\(err)").font(.caption).foregroundStyle(.red)
                    }
                }
                if !active.report.warnings.isEmpty {
                    ForEach(active.report.warnings, id: \.self) { warn in
                        Text("提醒：\(warn)").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private func cutsSection(_ active: ProposalReviewModel.PendingProposal) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("删减建议（\(active.checkedCutIndices.count)/\(active.proposal.cuts.count) 已选）")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Card(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(active.proposal.cuts.enumerated()), id: \.offset) { idx, cut in
                        let review = active.report.reviews.first { $0.kind == "cut" && $0.index == idx }
                        let isChecked = active.checkedCutIndices.contains(idx)
                        HStack(alignment: .top, spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { isChecked },
                                set: { _ in model.toggleCut(proposalID: active.id, index: idx) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(cut.category)
                                        .font(.caption2.monospaced())
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(tokens.palette.controlBackground, in: Capsule())
                                    if review?.requiresReview == true {
                                        Label("需人工复核", systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    } else {
                                        Label("低风险", systemImage: "checkmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.green)
                                    }
                                    if let startUs = cut.sourceStartUs {
                                        Text(String(format: "%.2fs", Double(startUs) / 1_000_000.0))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(cut.reason).font(.callout)
                                if let flags = review?.flags, !flags.isEmpty {
                                    Text("标记：\(flags.joined(separator: ", "))")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            if let startUs = cut.sourceStartUs {
                                Button("定位") {
                                    model.onJumpToTimeUs?(startUs)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        if idx < active.proposal.cuts.count - 1 { Divider() }
                    }
                }
            }
        }
    }

    private func replacementsSection(_ active: ProposalReviewModel.PendingProposal) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("逐字稿订正（\(active.checkedReplacementIndices.count)/\(active.proposal.replacements.count) 已选）")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Card(padding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(active.proposal.replacements.enumerated()), id: \.offset) { idx, rep in
                        let isChecked = active.checkedReplacementIndices.contains(idx)
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { isChecked },
                                set: { _ in model.toggleReplacement(proposalID: active.id, index: idx) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                            Text("\"\(rep.expectedText)\" → \"\(rep.replacementText)\"")
                                .font(.callout.monospaced())
                            if let reason = rep.reason, !reason.isEmpty {
                                Text(reason).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        if idx < active.proposal.replacements.count - 1 { Divider() }
                    }
                }
            }
        }
    }

    private func redactionsSection(_ active: ProposalReviewModel.PendingProposal, regions: [RedactionRegion]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { active.includeRedactions },
                set: { model.setIncludeRedactions(proposalID: active.id, included: $0) }
            )) {
                Text("应用隐私打码区域（\(regions.count) 处）")
                    .font(.subheadline.weight(.semibold))
            }
            .toggleStyle(.checkbox)

            Card(padding: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(regions) { region in
                        HStack {
                            Text(region.label ?? region.id).font(.callout)
                            Text(String(format: "%.1fs–%.1fs", Double(region.sourceStartUs) / 1e6, Double(region.sourceEndUs) / 1e6))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(region.style.rawValue)
                                .font(.caption2.monospaced())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(tokens.palette.controlBackground, in: Capsule())
                            Spacer()
                            Button("查看") {
                                model.onJumpToTimeUs?(region.sourceStartUs)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            if let active = model.selectedProposal {
                Text("已勾选 \(active.totalCheckedCount) 项变更，应用前自动保存撤销快照（⌘Z 可撤销）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("关闭") { dismiss() }
                .buttonStyle(.bordered)
            if let active = model.selectedProposal {
                Button("应用已勾选提案") {
                    model.applySelected()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!active.report.fingerprintMatched || active.totalCheckedCount == 0)
            }
        }
    }
}
