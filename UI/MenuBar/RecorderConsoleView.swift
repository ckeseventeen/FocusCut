import SwiftUI

/// 独立「录制控制台」窗口的 macOS 原生双栏工作室布局：左侧自适应实时预览与人像样式，右侧 416pt 分组检查器 + 固定底部操作栏。
struct RecorderConsoleView: View {

    @Environment(\.designTokens) private var tokens
    let model: RecorderModel
    var teleprompterModel: TeleprompterModel? = nil

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            workspaceBody
        }
        .frame(minWidth: 960, minHeight: 680)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(tokens.palette.windowBackground)
    }

    // MARK: - 紧凑工作室顶栏

    private var headerBar: some View {
        let presentation = RecorderPresentation.phaseDisplay(for: model.phase)

        return HStack(spacing: 12) {
            Image(systemName: "record.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.red)

            Text("FocusCut 录制控制台")
                .font(.headline)

            Text("\(model.recordingMode.shortTitle) · \(model.recordingQuality.title) · \(model.selectedSources.count) 路源")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(tokens.palette.controlBackground, in: Capsule())
                .overlay(Capsule().stroke(tokens.palette.border, lineWidth: 0.75))

            Spacer()

            if model.showFloatingPreviewHUD && model.phase == .idle {
                Button("悬浮预监", systemImage: "pip") {
                    model.onOpenFloatingHUDRequested?()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Label(presentation.text, systemImage: presentation.symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(presentation.tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(presentation.tint.opacity(0.12), in: Capsule())
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 11)
    }

    // MARK: - 双栏工作区

    private var workspaceBody: some View {
        HStack(spacing: 0) {
            stageColumn
            Divider()
            inspectorSidebar
        }
    }

    private var stageColumn: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("实时画面预览")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("录前调整构图，后期仍可随时修改")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    LiveCompositionPreviewCanvas(model: model, cornerRadius: 12)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("画面与人像样式")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !model.isCameraSelected {
                            Text("未开启摄像头")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(tokens.palette.controlBackground, in: Capsule())
                        }
                    }
                    RecorderPortraitQuickControls(model: model)
                        .disabled(model.phase.isActiveSession)
                        .opacity(model.phase.isActiveSession ? 0.72 : 1)
                }
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(tokens.palette.chromeBackground)
    }

    private var inspectorSidebar: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    if model.phase.isActiveSession {
                        RecordingIndicatorView(model: model, showsLivePreview: false)
                        if let teleprompterModel {
                            TeleprompterControlCard(model: teleprompterModel, isRecordingActive: true)
                        }
                        Card(padding: 12) {
                            RecorderFloatingHUDControl(model: model, usesSwitchStyle: true)
                        }
                    } else {
                        sourcesSection
                        if let teleprompterModel {
                            TeleprompterControlCard(model: teleprompterModel, isRecordingActive: false)
                        }
                        projectAndQualitySection
                        recordingOptionsSection
                    }
                }
                .padding(18)
            }

            if !model.phase.isActiveSession {
                Divider()
                stickyFooter
            }
        }
        .frame(width: 416)
        .frame(maxHeight: .infinity)
        .background(tokens.palette.windowBackground)
    }

    // MARK: - 右侧检查器分组

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("录制模式与采集源")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(model.selectedSources.count) 路已选")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            RecorderQuickModePicker(model: model)

            Card(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(model.sources.enumerated()), id: \.element.id) { index, source in
                        ConsoleSourceRow(model: model, source: source)
                        if index < model.sources.count - 1 {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private var projectAndQualitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("工程与画质")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Card(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Text("工程名称").font(.callout)
                        Spacer(minLength: 12)
                        TextField("留空自动按时间命名", text: Bindable(model).projectNameDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                    }

                    HStack(spacing: 12) {
                        Text("存储目录").font(.callout)
                        Spacer(minLength: 12)
                        Menu {
                            if !model.quickWorkspaceTargets.isEmpty {
                                Section("检测到项目录制目录") {
                                    ForEach(model.quickWorkspaceTargets) { target in
                                        Button("\(target.title) / \(AppConstants.contentFactoryRecordingSubdir)") {
                                            model.onSelectWorkspaceDirectory?(target.url)
                                        }
                                    }
                                }
                                Divider()
                            }
                            Button("选择其他目录…", systemImage: "folder.badge.plus") {
                                model.onBrowseWorkspaceDirectory?()
                            }
                        } label: {
                            Label(
                                model.workspaceDisplayName.isEmpty ? "默认目录" : model.workspaceDisplayName,
                                systemImage: "folder"
                            )
                            .lineLimit(1)
                            .truncationMode(.middle)
                        }
                    }

                    Divider()

                    HStack {
                        Text("录制规格").font(.callout)
                        Spacer()
                        Picker("录制规格", selection: Bindable(model).recordingQuality) {
                            ForEach(RecordingQuality.allCases) { quality in
                                Text(quality.title).tag(quality)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150, alignment: .trailing)
                    }

                    HStack {
                        Text("预估时长").font(.callout)
                        Spacer()
                        Picker("预估时长", selection: Bindable(model).preflightDurationMinutes) {
                            ForEach([5, 10, 15, 30, 60], id: \.self) { minutes in
                                Text("\(minutes) 分钟").tag(minutes)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150, alignment: .trailing)
                    }

                    if model.isMacScreenSelected && !model.availableWindows.isEmpty {
                        Divider()

                        HStack {
                            Text("画面范围").font(.callout)
                            Spacer(minLength: 12)
                            Menu {
                                Button("主显示器全屏") {
                                    model.selectCaptureWindow(id: nil, title: nil)
                                }
                                Divider()
                                ForEach(model.availableWindows.prefix(12)) { win in
                                    Button("\(win.appName) - \(win.title)") {
                                        model.selectCaptureWindow(id: win.id, title: win.title)
                                    }
                                }
                            } label: {
                                Text(model.selectedWindowTitle ?? "主显示器全屏")
                                    .lineLimit(1)
                            }
                        }

                        HStack {
                            Text("排除窗口").font(.callout)
                            Spacer(minLength: 12)
                            Menu(model.excludedWindowIDs.isEmpty ? "未排除" : "已排除 \(model.excludedWindowIDs.count) 个") {
                                ForEach(model.availableWindows.prefix(12)) { win in
                                    let excluded = model.excludedWindowIDs.contains(win.id)
                                    Button("\(excluded ? "✓ " : "")\(win.appName) - \(win.title)") {
                                        model.toggleExcludedWindow(win.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var recordingOptionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("录制选项")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Card(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    ConsoleToggleRow(
                        title: "录制系统声音（Mac 内录）",
                        subtitle: "录网页/视频声音时开启；外放录麦建议关闭防回声",
                        isOn: Bindable(model).captureSystemAudio
                    )

                    Divider()

                    ConsoleToggleRow(
                        title: "录制结束后自动离线语音转写",
                        subtitle: "使用本机离线识别，不上传音频",
                        isOn: Bindable(model).autoTranscribeAfterRecording
                    )

                    Divider()

                    RecorderFloatingHUDControl(model: model, usesSwitchStyle: true)
                }
            }
        }
    }

    // MARK: - 固定底部操作栏

    private var stickyFooter: some View {
        let isDiskInsufficient = RecorderPresentation.isDiskInsufficient(model: model)

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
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

            PrimaryButton(
                title: model.phase == .preflight ? "正在启动…" : "开始录制",
                systemImage: "record.circle.fill",
                isEnabled: model.canStart,
                tint: .red,
                controlSize: .large
            ) {
                model.start()
            }

            if let hint = model.emptyHint {
                Label(hint, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                ConsoleKeycapHint(keys: "⌘⇧2", label: "停止")
                ConsoleKeycapHint(keys: "⌥⌘Z", label: "缩放打点")
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(tokens.palette.chromeBackground.opacity(0.65))
    }
}
