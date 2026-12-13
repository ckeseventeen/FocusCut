import SwiftUI

/// 菜单栏与独立「录制设置」窗口共享的录制器面板：支持多设备选择、窗口范围/排除、画质、预估时长与磁盘预警放行。
struct MenuBarRecorderView: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let model: RecorderModel

    init(model: RecorderModel) {
        self.model = model
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
            } else if isOffscreenShot {
                idleContent
            } else {
                ScrollView {
                    idleContent
                }
                .frame(maxHeight: 540)
            }
        }
        .padding(tokens.spacing.panelPadding)
        .frame(width: tokens.metrics.menuBarWidth, alignment: .leading)
    }

    private var idleContent: some View {
        VStack(alignment: .leading, spacing: 10) {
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

            if !isOffscreenShot {
                recordingOptionsCard
            }

            Card(padding: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("磁盘预检（按 \(model.preflightDurationMinutes) 分钟）", systemImage: "internaldrive")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text(diskSummaryText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(isDiskInsufficient ? Color.red : Color.secondary)
                    }
                    ProgressBar(fraction: diskUseFraction, tint: isDiskInsufficient ? .red : nil)
                }
            }

            if case .blocked(let reason) = model.phase {
                let showBypass = {
                    if case .diskInsufficient = reason { return model.canBypassDiskWarning }
                    return false
                }()
                InlineNotice(
                    kind: .danger,
                    message: blockedMessage(reason),
                    actionTitle: showBypass ? "仍要开始录制" : "重新选择",
                    action: {
                        if showBypass { model.startBypassingDiskWarning() }
                        else { model.dismissBlock() }
                    },
                    secondaryActionTitle: showBypass ? "取消" : nil,
                    secondaryAction: { model.dismissBlock() }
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
            }

            Text("停止 ⌘⇧2 · 缩放打点 ⌥⌘Z")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var recordingOptionsCard: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("工程名称（留空自动按时间命名）", text: Bindable(model).projectNameDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)

                HStack {
                    Text("录制规格").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: Bindable(model).recordingQuality) {
                        ForEach(RecordingQuality.allCases) { q in
                            Text(q.title).tag(q)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    Picker("", selection: Bindable(model).preflightDurationMinutes) {
                        ForEach([5, 10, 15, 30, 60], id: \.self) { m in
                            Text("预估 \(m)m").tag(m)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }

                if !model.availableWindows.isEmpty {
                    HStack {
                        Text("画面范围").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Menu(model.selectedWindowTitle ?? "主显示器全屏") {
                            Button("主显示器全屏") { model.selectCaptureWindow(id: nil, title: nil) }
                            Divider()
                            ForEach(model.availableWindows.prefix(12)) { win in
                                Button("\(win.appName) - \(win.title)") {
                                    model.selectCaptureWindow(id: win.id, title: win.title)
                                }
                            }
                        }
                        .controlSize(.small)

                        Menu("排除(\(model.excludedWindowIDs.count))") {
                            ForEach(model.availableWindows.prefix(12)) { win in
                                let excluded = model.excludedWindowIDs.contains(win.id)
                                Button("\(excluded ? "✓ " : "")\(win.appName) - \(win.title)") {
                                    model.toggleExcludedWindow(win.id)
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                }

                Toggle("录制结束后自动离线语音转写", isOn: Bindable(model).autoTranscribeAfterRecording)
                    .font(.caption)
                    .toggleStyle(.checkbox)
            }
        }
    }

    @ViewBuilder
    private func sourceControl(_ source: RecorderModel.Source) -> some View {
        let choices = model.deviceChoices(for: source.kind)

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
                .controlSize(.mini)
            }
        }

        let permission = source.kind.requiredPermission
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
        case .blocked, .recording: .red
        case .paused: .orange
        case .finalizing: .accentColor
        }
    }

    private func blockedMessage(_ reason: RecorderModel.BlockReason) -> String {
        switch reason {
        case .noSourceSelected: return "至少选择一个画面源才能开始录制"
        case .permissionDenied(let kind): return "\(kind.deniedHint)。\(kind.alternative)"
        case .diskInsufficient(let required, let available):
            return "按 \(model.preflightDurationMinutes) 分钟预估需 \(Timecode.bytes(required))，当前可用 \(Timecode.bytes(available))"
        case .message(let text): return text
        }
    }
}
