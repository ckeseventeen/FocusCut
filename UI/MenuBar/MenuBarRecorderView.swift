import SwiftUI

/// 菜单栏录制器（ui.md §1）。
///
/// 骨架阶段：状态流转和预检逻辑是真的，采集本身不接——W2 的 T-10 ~ T-12 落地。
struct MenuBarRecorderView: View {

    @Environment(\.designTokens) private var tokens
    @State private var model: RecorderModel

    init(model: RecorderModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.m) {
            header

            if model.phase.isRecordingOrPaused {
                RecordingIndicatorView(model: model)
            } else {
                sourceList
                preflight
                footer
            }
        }
        .padding(tokens.spacing.panelPadding)
        .frame(width: tokens.metrics.menuBarWidth, alignment: .leading)
        .background(tokens.palette.windowBackground)
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: tokens.spacing.xs) {
            Text("FocusCut")
                .font(.system(size: tokens.type.title, weight: .semibold))
                .foregroundStyle(tokens.palette.textPrimary)
            Spacer(minLength: 0)
            StatusBadge(text: phaseText, color: phaseColor)
        }
    }

    private var phaseText: String {
        switch model.phase {
        case .idle: return "待命"
        case .preflight: return "预检中"
        case .blocked: return "无法开始"
        case .recording: return "录制中"
        case .paused: return "已暂停"
        case .finalizing: return "收尾中"
        }
    }

    private var phaseColor: Color {
        switch model.phase {
        case .recording: return tokens.palette.recording
        case .paused: return tokens.palette.warning
        case .blocked: return tokens.palette.danger
        case .finalizing, .preflight: return tokens.palette.accent
        case .idle: return tokens.palette.success
        }
    }

    // MARK: - 源清单

    private var sourceList: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            SectionLabel(text: "采集源")
            ForEach(model.sources) { source in
                SourceRow(source: source) {
                    model.toggle(source.id)
                }
                if source.isSelected,
                   model.permissions.status(of: source.kind.requiredPermission) != .granted {
                    PermissionNoticeView(kind: source.kind.requiredPermission)
                }
            }
        }
    }

    // MARK: - 磁盘预检

    private var preflight: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.xxs) {
            SectionLabel(text: "磁盘预检")
            Text(preflightText)
                .font(.system(size: tokens.type.caption))
                .foregroundStyle(tokens.palette.textSecondary)
                .lineSpacing(tokens.type.bodyLineSpacing)
        }
    }

    private var preflightText: String {
        guard model.estimatedBytesPerMinute > 0 else {
            return "勾选采集源后显示预计占用"
        }
        return "录 30 分钟约需 \(Timecode.bytes(model.requiredDiskBytes))，可用 \(Timecode.bytes(model.availableDiskBytes))"
    }

    // MARK: - 底部操作

    private var footer: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            if case .blocked(let reason) = model.phase {
                InlineNotice(
                    kind: .danger,
                    message: blockedMessage(reason),
                    actionTitle: "重新选择",
                    action: { model.dismissBlock() }
                )
            }

            PrimaryButton(
                title: "开始录制",
                systemImage: "record.circle",
                isEnabled: model.canStart
            ) {
                model.start()
            }

            if let hint = model.emptyHint {
                Text(hint)
                    .font(.system(size: tokens.type.caption))
                    .foregroundStyle(tokens.palette.textWeak)
            }

            Text("⌘⇧2 停止录制")
                .font(.system(size: tokens.type.caption))
                .foregroundStyle(tokens.palette.textWeak)
        }
    }

    private func blockedMessage(_ reason: RecorderModel.BlockReason) -> String {
        switch reason {
        case .noSourceSelected:
            return "至少选择一个画面源才能开始录制"
        case .permissionDenied(let kind):
            return "\(kind.deniedHint)。\(kind.alternative)"
        case .diskInsufficient(let required, let available):
            return "磁盘空间不足：需要 \(Timecode.bytes(required))，可用 \(Timecode.bytes(available))"
        }
    }
}

/// 一行采集源。
private struct SourceRow: View {

    @Environment(\.designTokens) private var tokens
    @State private var isHovering = false

    let source: RecorderModel.Source
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: tokens.spacing.xs) {
                Image(systemName: source.isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(source.isSelected ? tokens.palette.accent : tokens.palette.textWeak)
                Image(systemName: source.kind.systemImage)
                    .foregroundStyle(tokens.palette.textSecondary)
                    .frame(width: tokens.type.title)
                VStack(alignment: .leading, spacing: 0) {
                    Text(source.kind.title)
                        .font(.system(size: tokens.type.body))
                        .foregroundStyle(tokens.palette.textPrimary)
                    Text(source.subtitle)
                        .font(.system(size: tokens.type.caption))
                        .foregroundStyle(tokens.palette.textSecondary)
                }
                Spacer(minLength: 0)
                if let reason = source.unavailableReason {
                    Text(reason)
                        .font(.system(size: tokens.type.caption))
                        .foregroundStyle(tokens.palette.textWeak)
                }
            }
            .padding(.vertical, tokens.spacing.xxs)
            .padding(.horizontal, tokens.spacing.xs)
            .background(
                RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                    .fill(tokens.palette.textWeak.opacity(isHovering && source.isSelectable ? 0.12 : 0))
            )
            .opacity(source.isSelectable ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!source.isSelectable)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.18), value: isHovering)
    }
}
