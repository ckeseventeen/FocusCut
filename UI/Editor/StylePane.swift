import SwiftUI

/// 使用原生 Form 控件编辑画面样式、选择或导入壁纸，以及查看/补充工程轨道。
struct StylePane: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let model: EditorModel
    let onImport: (ImportedTrackRole) -> Void
    @State private var sliderDragOriginStyle: Style?

    init(
        model: EditorModel,
        onImport: @escaping (ImportedTrackRole) -> Void = { _ in }
    ) {
        self.model = model
        self.onImport = onImport
    }

    var body: some View {
        if isOffscreenShot {
            screenshotContent
        } else {
            nativeForm
        }
    }

    private var nativeForm: some View {
        Form {
            Section("壁纸") {
                WallpaperSwatchGrid(
                    currentWallpaper: model.style.wallpaper,
                    isCustomWallpaper: isCustomWallpaper,
                    onSelect: { value in model.updateStyle { $0.wallpaper = value } },
                    onImportCustom: { onImport(.wallpaper) }
                )
            }

            ZoomInspectorSection(model: model)

            Section("画面") {
                LabeledContent("内边距", value: "\(model.style.paddingPx) px")
                Slider(
                    value: Binding(
                        get: { Double(model.style.paddingPx) },
                        set: { value in model.previewStyle { $0.paddingPx = Int(value) } }
                    ),
                    in: 0...120,
                    step: 4,
                    onEditingChanged: handleStyleSliderEditing
                )
                .accessibilityLabel("内边距")

                LabeledContent("画面圆角", value: "\(model.style.cornerRadiusPx) px")
                Slider(
                    value: Binding(
                        get: { Double(model.style.cornerRadiusPx) },
                        set: { value in model.previewStyle { $0.cornerRadiusPx = Int(value) } }
                    ),
                    in: 0...40,
                    step: 2,
                    onEditingChanged: handleStyleSliderEditing
                )
                .accessibilityLabel("画面圆角")
            }

            Section("人像画中画") {
                let portraitOff = model.style.portraitMode == PortraitModeOption.off.rawValue

                Picker("模式", selection: Binding(
                    get: { model.style.portraitMode },
                    set: { value in model.updateStyle { $0.portraitMode = value } }
                )) {
                    ForEach(PortraitModeOption.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                PortraitShapePickerRow(
                    selection: model.style.portraitShape,
                    isDisabled: portraitOff,
                    onSelect: { value in model.updateStyle { $0.portraitShape = value } }
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text("屏幕位置").font(.caption).foregroundStyle(.secondary)
                    PortraitPositionMatrix(
                        selection: model.style.portraitCorner,
                        isDisabled: portraitOff,
                        onSelect: { value in model.updateStyle { $0.portraitCorner = value } }
                    )
                }

                LabeledContent("大小", value: "\(Int((model.style.portraitScale * 100).rounded()))%")
                PortraitSizePresetRow(
                    currentScale: model.style.portraitScale,
                    isDisabled: portraitOff,
                    onSelect: { value in model.updateStyle { $0.portraitScale = value } }
                )
                Slider(
                    value: Binding(
                        get: { model.style.portraitScale },
                        set: { value in model.previewStyle { $0.portraitScale = value } }
                    ),
                    in: AppConstants.portraitMinScale...AppConstants.portraitMaxScale,
                    step: 0.02,
                    onEditingChanged: handleStyleSliderEditing
                )
                .disabled(portraitOff)

                Toggle("水平镜像翻转", isOn: Binding(
                    get: { model.style.portraitMirrored },
                    set: { value in model.updateStyle { $0.portraitMirrored = value } }
                ))
                .disabled(portraitOff)

                Toggle("自然肤质磨皮（不瘦脸）", isOn: Binding(
                    get: { model.style.portraitBeautyEnabled },
                    set: { value in model.updateStyle { $0.portraitBeautyEnabled = value } }
                ))
                .disabled(portraitOff)
            }

            Section("音频混音") {
                Toggle("静音麦克风", isOn: Binding(
                    get: { model.style.micMuted },
                    set: { value in model.updateStyle { $0.micMuted = value } }
                ))
                LabeledContent("麦克风音量", value: "\(Int((model.style.micVolume * 100).rounded()))%")
                Slider(
                    value: Binding(
                        get: { model.style.micVolume },
                        set: { value in model.previewStyle { $0.micVolume = value } }
                    ),
                    in: 0...1.5,
                    step: 0.05,
                    onEditingChanged: handleStyleSliderEditing
                )
                .disabled(model.style.micMuted)

                Toggle("静音系统 / 原声", isOn: Binding(
                    get: { model.style.systemAudioMuted },
                    set: { value in model.updateStyle { $0.systemAudioMuted = value } }
                ))
                LabeledContent("系统音量", value: "\(Int((model.style.systemAudioVolume * 100).rounded()))%")
                Slider(
                    value: Binding(
                        get: { model.style.systemAudioVolume },
                        set: { value in model.previewStyle { $0.systemAudioVolume = value } }
                    ),
                    in: 0...1.5,
                    step: 0.05,
                    onEditingChanged: handleStyleSliderEditing
                )
                .disabled(model.style.systemAudioMuted)

                Toggle("配乐 / 系统音自动闪避人声", isOn: Binding(
                    get: { model.style.autoDuckBgmEnabled },
                    set: { value in model.updateStyle { $0.autoDuckBgmEnabled = value } }
                ))
                .disabled(model.style.micMuted || model.style.systemAudioMuted)
            }

            Section("交互增强") {
                Toggle("iOS 设备边框", isOn: Binding(
                    get: { model.style.iosBezelEnabled },
                    set: { value in model.updateStyle { $0.iosBezelEnabled = value } }
                ))
                Toggle("平滑光标", isOn: Binding(
                    get: { model.style.cursorEnabled },
                    set: { value in model.updateStyle { $0.cursorEnabled = value } }
                ))
                Toggle("点击波纹", isOn: Binding(
                    get: { model.style.clickEffectEnabled },
                    set: { value in model.updateStyle { $0.clickEffectEnabled = value } }
                ))
                Toggle("快捷键角标", isOn: Binding(
                    get: { model.style.keystrokeOverlayEnabled },
                    set: { value in model.updateStyle { $0.keystrokeOverlayEnabled = value } }
                ))
                Toggle("烧录成片字幕", isOn: Binding(
                    get: { model.style.subtitlesBurnEnabled },
                    set: { value in model.updateStyle { $0.subtitlesBurnEnabled = value } }
                ))
                Toggle("顶部章节进度条", isOn: Binding(
                    get: { model.style.chapterBarEnabled },
                    set: { value in model.updateStyle { $0.chapterBarEnabled = value } }
                ))
                Toggle("光标静止淡出", isOn: Binding(
                    get: { model.style.cursorIdleFadeEnabled },
                    set: { value in model.updateStyle { $0.cursorIdleFadeEnabled = value } }
                ))
                Toggle("缩放时人像缩小避让", isOn: Binding(
                    get: { model.style.portraitShrinkOnZoom },
                    set: { value in model.updateStyle { $0.portraitShrinkOnZoom = value } }
                ))
            }

            Section("工程素材（\(model.project.tracks.count) 轨）") {
                ForEach(model.project.tracks, id: \.id) { track in
                    LabeledContent(trackRoleTitle(track.type)) {
                        Text(track.device ?? URL(fileURLWithPath: track.file).lastPathComponent)
                            .font(.caption)
                            .lineLimit(1)
                    }
                }
                HStack {
                    Button("添摄像头", systemImage: "video") {
                        onImport(.camera)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("换配音", systemImage: "waveform") {
                        onImport(.microphone)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(tokens.palette.windowBackground)
    }

    private var screenshotContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("样式").font(.title3.weight(.semibold))
            Group {
                Text("壁纸").font(.headline)
                Label(WallpaperOption.displayTitle(for: model.style.wallpaper), systemImage: "paintpalette")
                Divider()
                Text("画面").font(.headline)
                LabeledContent("内边距", value: "\(model.style.paddingPx) px")
                LabeledContent("画面圆角", value: "\(model.style.cornerRadiusPx) px")
                Divider()
                Text("人像").font(.headline)
                LabeledContent("模式 / 样式", value: "\(PortraitModeOption.displayTitle(for: model.style.portraitMode)) · \(PortraitShapeOption.displayTitle(for: model.style.portraitShape))")
                LabeledContent("位置 / 大小", value: "\(PortraitCornerOption.displayTitle(for: model.style.portraitCorner)) · \(Int((model.style.portraitScale * 100).rounded()))%")
                Divider()
                Text("音频混音").font(.headline)
                LabeledContent("麦克风", value: model.style.micMuted ? "已静音" : "\(Int((model.style.micVolume * 100).rounded()))%")
                LabeledContent("系统原声", value: model.style.systemAudioMuted ? "已静音" : "\(Int((model.style.systemAudioVolume * 100).rounded()))%")
                Divider()
                Text("交互增强").font(.headline)
                screenshotOption("iOS 设备边框", enabled: model.style.iosBezelEnabled)
                screenshotOption("平滑光标", enabled: model.style.cursorEnabled)
                screenshotOption("点击波纹", enabled: model.style.clickEffectEnabled)
                screenshotOption("快捷键角标", enabled: model.style.keystrokeOverlayEnabled)
                screenshotOption("烧录成片字幕", enabled: model.style.subtitlesBurnEnabled)
                screenshotOption("顶部章节进度条", enabled: model.style.chapterBarEnabled)
                screenshotOption("光标静止淡出", enabled: model.style.cursorIdleFadeEnabled)
                screenshotOption("缩放时人像缩小避让", enabled: model.style.portraitShrinkOnZoom)
            }
            .font(.callout)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func screenshotOption(_ title: String, enabled: Bool) -> some View {
        Label(title, systemImage: enabled ? "checkmark.square.fill" : "square")
            .foregroundStyle(enabled ? Color.primary : Color.secondary)
    }

    private var isCustomWallpaper: Bool {
        WallpaperOption(rawValue: model.style.wallpaper) == nil
    }

    private func trackRoleTitle(_ type: TrackType) -> String {
        switch type {
        case .macScreen: return "主画面"
        case .iosScreen: return "iOS 画面"
        case .camera: return "摄像头"
        case .microphone: return "音轨"
        case .systemAudio: return "系统声音"
        }
    }

    private func handleStyleSliderEditing(_ editing: Bool) {
        if editing {
            if sliderDragOriginStyle == nil {
                sliderDragOriginStyle = model.style
            }
        } else if let origin = sliderDragOriginStyle {
            sliderDragOriginStyle = nil
            model.commitStyleDrag(from: origin)
        }
    }
}
