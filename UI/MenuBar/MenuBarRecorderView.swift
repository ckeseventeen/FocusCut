import SwiftUI

/// 菜单栏与独立「录制控制台」窗口的录制器入口；独立窗口使用宽松双栏 `RecorderConsoleView`，菜单栏与离屏截图保留紧凑布局。
struct MenuBarRecorderView: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let model: RecorderModel
    var teleprompterModel: TeleprompterModel? = nil
    var isStandaloneWindow: Bool = false

    init(
        model: RecorderModel,
        teleprompterModel: TeleprompterModel? = nil,
        isStandaloneWindow: Bool = false
    ) {
        self.model = model
        self.teleprompterModel = teleprompterModel
        self.isStandaloneWindow = isStandaloneWindow
    }

    var body: some View {
        if isStandaloneWindow && !isOffscreenShot {
            RecorderConsoleView(model: model, teleprompterModel: teleprompterModel)
        } else {
            compactPanel
        }
    }

    private var compactPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar

            if model.phase.isActiveSession {
                RecordingIndicatorView(model: model)
            } else if isOffscreenShot {
                idleContent
            } else {
                ScrollView {
                    idleContent
                }
                .frame(maxHeight: 580)
            }
        }
        .padding(tokens.spacing.panelPadding)
        .frame(width: tokens.metrics.menuBarWidth, alignment: .leading)
    }

    private var headerBar: some View {
        let presentation = RecorderPresentation.phaseDisplay(for: model.phase)

        return HStack(spacing: 10) {
            Image(systemName: "record.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.red)
            Text("FocusCut 录制控制台")
                .font(.title3.weight(.semibold))
            Spacer()
            Label(presentation.text, systemImage: presentation.symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(presentation.tint)
        }
    }

    private var idleContent: some View {
        let isDiskInsufficient = RecorderPresentation.isDiskInsufficient(model: model)

        return VStack(alignment: .leading, spacing: 10) {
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
                            RecorderSourceRow(model: model, source: source, isOffscreenShot: isOffscreenShot)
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
                        Text(RecorderPresentation.diskSummaryText(model: model))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(isDiskInsufficient ? Color.red : Color.secondary)
                    }
                    ProgressBar(
                        fraction: RecorderPresentation.diskUseFraction(model: model),
                        tint: isDiskInsufficient ? .red : nil
                    )
                }
            }

            if case .blocked(let reason) = model.phase {
                let showBypass = RecorderPresentation.canBypass(reason: reason, model: model)
                InlineNotice(
                    kind: .danger,
                    message: RecorderPresentation.blockedMessage(reason, model: model),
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

                Toggle(isOn: Bindable(model).captureSystemAudio) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("录制系统声音（Mac 内录）")
                            .font(.callout)
                        Text("录网页/视频声音时开启；外放录麦建议关闭防回声")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)

                Toggle("录制结束后自动离线语音转写", isOn: Bindable(model).autoTranscribeAfterRecording)
                    .font(.callout)
                    .toggleStyle(.checkbox)

                if let teleprompterModel {
                    Divider()
                    TeleprompterCompactToggleRow(model: teleprompterModel)
                }

                Divider()

                RecorderFloatingHUDControl(model: model)
            }
        }
    }
}
