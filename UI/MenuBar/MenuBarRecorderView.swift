import SwiftUI

/// 菜单栏录制器弹窗与独立录制窗口：使用紧凑自适应的原生分组卡片、复选框和标准按钮。
struct MenuBarRecorderView: View {

    @Environment(\.designTokens) private var tokens
    let model: RecorderModel

    init(model: RecorderModel) {
        self.model = model
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("FocusCut", systemImage: "record.circle")
                    .font(.headline)
                Spacer()
                Label(phaseText, systemImage: phaseSymbol)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(phaseTint)
            }

            if model.phase.isActiveSession {
                RecordingIndicatorView(model: model)
            } else {
                idleContent
            }
        }
        .padding(tokens.spacing.panelPadding)
        .frame(width: tokens.metrics.menuBarWidth, alignment: .leading)
    }

    private var idleContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("采集源")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(model.selectedSources.count) 路已选")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Card(padding: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(model.sources.enumerated()), id: \.element.id) { index, source in
                            sourceControl(source)
                            if index < model.sources.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }

            Card(padding: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("磁盘预检", systemImage: "internaldrive")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text(diskSummaryText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(isDiskInsufficient ? Color.red : Color.secondary)
                    }
                    ProgressBar(
                        fraction: diskUseFraction,
                        tint: isDiskInsufficient ? .red : nil
                    )
                }
            }

            if case .blocked(let reason) = model.phase {
                InlineNotice(
                    kind: .danger,
                    message: blockedMessage(reason),
                    actionTitle: "重新选择",
                    action: { model.dismissBlock() }
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                PrimaryButton(
                    title: model.phase == .preflight ? "正在启动…" : "开始录制",
                    systemImage: "record.circle.fill",
                    isEnabled: model.canStart,
                    tint: .red
                ) {
                    model.start()
                }

                if let hint = model.emptyHint {
                    Label(hint, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if model.selectedWindowID != nil || !model.excludedWindowIDs.isEmpty {
                    Text(model.scopeSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Text("停止 ⌘⇧2 · 缩放打点 ⌥⌘Z")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private func sourceControl(_ source: RecorderModel.Source) -> some View {
        Toggle(isOn: Binding(
            get: { source.isSelected },
            set: { selected in
                if selected != source.isSelected {
                    model.toggle(source.id)
                }
            }
        )) {
            HStack(spacing: 8) {
                Image(systemName: source.kind.systemImage)
                    .foregroundStyle(source.isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.kind.title)
                        .font(.callout.weight(.medium))
                    Text(source.unavailableReason ?? source.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(!source.isSelectable)

        let permission = source.kind.requiredPermission
        if source.isSelected, model.permissions.status(of: permission) != .granted {
            PermissionNoticeView(
                kind: permission,
                status: model.permissions.status(of: permission),
                onRequest: { model.requestPermission(permission) },
                onRefresh: { model.refreshPermissions() }
            )
        }

        if source.isSelected,
           source.kind == .macScreen,
           model.permissions.status(of: .accessibility) != .granted {
            PermissionNoticeView(
                kind: .accessibility,
                status: model.permissions.status(of: .accessibility),
                onRequest: { model.requestPermission(.accessibility) },
                onRefresh: { model.refreshPermissions() }
            )
        }
    }

    private var isDiskInsufficient: Bool {
        model.estimatedBytesPerMinute > 0 && model.availableDiskBytes < model.requiredDiskBytes
    }

    private var diskSummaryText: String {
        guard model.estimatedBytesPerMinute > 0 else { return "未选采集源" }
        return "需 \(Timecode.bytes(model.requiredDiskBytes)) / 可用 \(Timecode.bytes(model.availableDiskBytes))"
    }

    private var diskUseFraction: Double {
        guard model.estimatedBytesPerMinute > 0 else { return 0 }
        guard model.availableDiskBytes > 0 else { return 1 }
        return min(1, Double(model.requiredDiskBytes) / Double(model.availableDiskBytes))
    }

    private var phaseText: String {
        switch model.phase {
        case .idle: "待命"
        case .preflight: "预检中"
        case .blocked: "无法开始"
        case .recording: "录制中"
        case .paused: "已暂停"
        case .finalizing: "收尾中"
        }
    }

    private var phaseSymbol: String {
        switch model.phase {
        case .idle: "checkmark.circle"
        case .preflight: "ellipsis.circle"
        case .blocked: "exclamationmark.circle"
        case .recording: "record.circle.fill"
        case .paused: "pause.circle.fill"
        case .finalizing: "arrow.clockwise.circle"
        }
    }

    private var phaseTint: Color {
        switch model.phase {
        case .idle: .secondary
        case .preflight: .accentColor
        case .blocked: .red
        case .recording: .red
        case .paused: .orange
        case .finalizing: .accentColor
        }
    }

    private func blockedMessage(_ reason: RecorderModel.BlockReason) -> String {
        switch reason {
        case .noSourceSelected:
            "至少选择一个画面源才能开始录制"
        case .permissionDenied(let kind):
            "\(kind.deniedHint)。\(kind.alternative)"
        case .diskInsufficient(let required, let available):
            "磁盘空间不足：需要 \(Timecode.bytes(required))，可用 \(Timecode.bytes(available))"
        case .message(let text):
            text
        }
    }
}
