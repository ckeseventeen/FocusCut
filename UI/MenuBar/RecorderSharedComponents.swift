import SwiftUI

/// 菜单栏弹窗与独立「录制控制台」共享的展示计算、紧凑采集源行与悬浮小窗控制组件。
@MainActor
enum RecorderPresentation {

    struct PhaseDisplay {
        let text: String
        let symbol: String
        let tint: Color
    }

    static func phaseDisplay(for phase: RecorderModel.Phase) -> PhaseDisplay {
        switch phase {
        case .idle: PhaseDisplay(text: "待命", symbol: "checkmark.circle", tint: .secondary)
        case .preflight: PhaseDisplay(text: "预检中", symbol: "ellipsis.circle", tint: .accentColor)
        case .blocked: PhaseDisplay(text: "无法开始", symbol: "exclamationmark.circle", tint: .red)
        case .recording: PhaseDisplay(text: "录制中", symbol: "record.circle.fill", tint: .red)
        case .paused: PhaseDisplay(text: "已暂停", symbol: "pause.circle.fill", tint: .orange)
        case .finalizing: PhaseDisplay(text: "收尾中", symbol: "arrow.clockwise.circle", tint: .accentColor)
        }
    }

    static func isDiskInsufficient(model: RecorderModel) -> Bool {
        model.estimatedBytesPerMinute > 0 && model.availableDiskBytes < model.requiredDiskBytes
    }

    static func diskSummaryText(model: RecorderModel) -> String {
        guard model.estimatedBytesPerMinute > 0 else { return "未选采集源" }
        return "需 \(Timecode.bytes(model.requiredDiskBytes)) / 可用 \(Timecode.bytes(model.availableDiskBytes))"
    }

    static func diskUseFraction(model: RecorderModel) -> Double {
        guard model.estimatedBytesPerMinute > 0 else { return 0 }
        guard model.availableDiskBytes > 0 else { return 1 }
        return min(1, Double(model.requiredDiskBytes) / Double(model.availableDiskBytes))
    }

    static func canBypass(reason: RecorderModel.BlockReason, model: RecorderModel) -> Bool {
        if case .diskInsufficient = reason { return model.canBypassDiskWarning }
        return false
    }

    static func blockedMessage(_ reason: RecorderModel.BlockReason, model: RecorderModel) -> String {
        switch reason {
        case .noSourceSelected: return "至少选择一个采集源才能开始录制"
        case .permissionDenied(let kind): return "\(kind.deniedHint)。\(kind.alternative)"
        case .diskInsufficient(let required, let available):
            return "按 \(model.preflightDurationMinutes) 分钟预估需 \(Timecode.bytes(required))，当前可用 \(Timecode.bytes(available))"
        case .message(let text): return text
        }
    }
}

/// 紧凑版采集源勾选行（用于 `MenuBarExtra` 弹窗与 `ShotRenderer` 离屏截图路径）。
struct RecorderSourceRow: View {

    let model: RecorderModel
    let source: RecorderModel.Source
    let isOffscreenShot: Bool

    var body: some View {
        let choices = model.deviceChoices(for: source.kind)
        let permission = source.kind.requiredPermission

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(
                    get: { source.isSelected },
                    set: { selected in
                        if selected != source.isSelected { model.toggle(source.id) }
                    }
                )) {
                    HStack(spacing: 8) {
                        Image(systemName: source.kind.systemImage)
                            .foregroundStyle(source.isSelected ? Color.accentColor : Color.secondary)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(source.kind.title).font(.callout.weight(.medium))
                            Text(source.unavailableReason ?? source.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(!source.isSelectable)

                Spacer(minLength: 4)

                if !isOffscreenShot && choices.count > 1 && source.isSelectable {
                    Menu("切换") {
                        ForEach(choices) { choice in
                            let isCurrent = model.selectedDeviceID(for: source.kind) == choice.id
                            Button("\(isCurrent ? "✓ " : "")\(choice.name)") {
                                model.selectDevice(id: choice.id, for: source.kind)
                            }
                        }
                    }
                    .controlSize(.small)
                }
            }

            if source.isSelected, model.permissions.status(of: permission) != .granted {
                PermissionNoticeView(
                    kind: permission,
                    status: model.permissions.status(of: permission),
                    onRequest: { model.requestPermission(permission) },
                    onRefresh: { model.refreshPermissions() }
                )
            }

            if source.isSelected, source.kind == .macScreen,
               model.permissions.status(of: .accessibility) != .granted {
                PermissionNoticeView(
                    kind: .accessibility,
                    status: model.permissions.status(of: .accessibility),
                    onRequest: { model.requestPermission(.accessibility) },
                    onRefresh: { model.refreshPermissions() }
                )
            }
        }
    }
}

/// 桌面悬浮预览小窗控制项；独立控制台传 `usesSwitchStyle: true` 呈现右对齐原生开关。
struct RecorderFloatingHUDControl: View {

    let model: RecorderModel
    var usesSwitchStyle: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if usesSwitchStyle {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("录制时显示桌面悬浮预览小窗")
                            .font(.callout)
                        Text("自动对录屏隐身，不会录进成片")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Toggle("录制时显示桌面悬浮预览小窗", isOn: Bindable(model).showFloatingPreviewHUD)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            } else {
                Toggle(isOn: Bindable(model).showFloatingPreviewHUD) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("录制时显示桌面悬浮预览小窗")
                            .font(.callout)
                        Text("自动对录屏隐身，不会录进成片")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }

            if model.showFloatingPreviewHUD {
                HStack(spacing: 8) {
                    Picker("小窗视图", selection: Bindable(model).floatingPreviewMode) {
                        ForEach(FloatingPreviewMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)

                    if model.phase == .idle {
                        Button("打开小窗") {
                            model.onOpenFloatingHUDRequested?()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}

/// 独立「录制控制台」使用的 macOS 原生采集源行（圆角图标徽章 + 右对齐开关）。
struct ConsoleSourceRow: View {

    @Environment(\.designTokens) private var tokens
    let model: RecorderModel
    let source: RecorderModel.Source

    var body: some View {
        let choices = model.deviceChoices(for: source.kind)
        let permission = source.kind.requiredPermission
        let isHighlighted = source.isSelected && source.isSelectable

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHighlighted ? tokens.palette.accent.opacity(0.14) : tokens.palette.controlBackground)
                    Image(systemName: source.kind.systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isHighlighted ? tokens.palette.accent : Color.secondary)
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 1) {
                    Text(source.kind.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(source.isSelectable ? Color.primary : Color.secondary)
                    Text(source.unavailableReason ?? source.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if choices.count > 1 && source.isSelectable {
                    Menu("切换") {
                        ForEach(choices) { choice in
                            let isCurrent = model.selectedDeviceID(for: source.kind) == choice.id
                            Button("\(isCurrent ? "✓ " : "")\(choice.name)") {
                                model.selectDevice(id: choice.id, for: source.kind)
                            }
                        }
                    }
                    .controlSize(.small)
                }

                Toggle(source.kind.title, isOn: Binding(
                    get: { source.isSelected },
                    set: { selected in
                        if selected != source.isSelected { model.toggle(source.id) }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!source.isSelectable)
            }

            if source.isSelected, model.permissions.status(of: permission) != .granted {
                PermissionNoticeView(
                    kind: permission,
                    status: model.permissions.status(of: permission),
                    onRequest: { model.requestPermission(permission) },
                    onRefresh: { model.refreshPermissions() }
                )
            }

            if source.isSelected, source.kind == .macScreen,
               model.permissions.status(of: .accessibility) != .granted {
                PermissionNoticeView(
                    kind: .accessibility,
                    status: model.permissions.status(of: .accessibility),
                    onRequest: { model.requestPermission(.accessibility) },
                    onRefresh: { model.refreshPermissions() }
                )
            }
        }
    }
}

/// 独立「录制控制台」使用的右对齐原生开关选项行。
struct ConsoleToggleRow: View {

    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

/// 独立「录制控制台」一键场景切换（录屏 / 人像口播 / 纯口播）。
struct RecorderQuickModePicker: View {

    @Environment(\.designTokens) private var tokens
    let model: RecorderModel

    private let presets: [RecordingMode] = [.screen, .cameraOnly, .audioOnly]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.rawValue) { preset in
                let isCurrent = model.recordingMode == preset
                let available = model.canSelectMode(preset)
                Button {
                    model.applyRecordingMode(preset)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: preset.systemImage)
                            .font(.system(size: 11, weight: .semibold))
                        Text(preset.shortTitle)
                            .font(.caption.weight(isCurrent ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .foregroundStyle(isCurrent ? Color.white : (available ? Color.primary : Color.secondary))
                    .background(
                        isCurrent ? tokens.palette.accent : tokens.palette.controlBackground,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(isCurrent ? tokens.palette.accent : tokens.palette.border, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!available || model.phase.isActiveSession)
                .opacity(available ? 1 : 0.45)
            }
        }
    }
}

/// 底部操作栏快捷键键帽提示。
struct ConsoleKeycapHint: View {

    @Environment(\.designTokens) private var tokens
    let keys: String
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Text(keys)
                .font(.caption2.weight(.medium).monospaced())
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(tokens.palette.controlBackground, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(tokens.palette.border, lineWidth: 0.75))
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
