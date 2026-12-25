import SwiftUI

/// 录制实时画面+人像组合预览、录前人像预设微调条、以及录屏隐身桌面悬浮小窗视图。
struct LiveCompositionPreviewCanvas: View {

    @Environment(\.designTokens) private var tokens
    let model: RecorderModel
    var allowManualRefresh: Bool = true
    var cornerRadius: CGFloat = 10

    var body: some View {
        GeometryReader { proxy in
            let canvas = proxy.size
            let inset = max(6, canvas.height * 0.06)
            let screenW = max(10, canvas.width - inset * 2)
            let screenH = max(10, canvas.height - inset * 2)

            ZStack {
                WallpaperView(name: model.previewWallpaper)

                screenLayer(width: screenW, height: screenH, canvas: canvas)

                if model.recordingMode == .screen
                    && model.isCameraSelected
                    && model.previewPortraitMode != PortraitModeOption.off.rawValue {
                    portraitLayer(in: canvas)
                }

                statusOverlay
            }
            .frame(width: canvas.width, height: canvas.height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(tokens.palette.border, lineWidth: 1)
            )
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
    }

    @ViewBuilder
    private func screenLayer(width: CGFloat, height: CGFloat, canvas: CGSize) -> some View {
        let radius = max(6, canvas.height * 0.03)
        Group {
            switch model.recordingMode {
            case .cameraOnly:
                if let camCG = model.liveCameraPreviewImage {
                    Image(decorative: camCG, scale: 1.0)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(x: model.previewPortraitMirrored ? -1 : 1, y: 1)
                } else {
                    ZStack {
                        LinearGradient(colors: [Color(hex: 0x1E293B), Color(hex: 0x0F172A)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        VStack(spacing: 8) {
                            Image(systemName: "person.crop.rectangle.fill").font(.system(size: min(width, height) * 0.18)).foregroundStyle(.white.opacity(0.75))
                            Text("人像单轨模式 · 等待摄像头画面…").font(.caption).foregroundStyle(.white.opacity(0.72))
                        }
                    }
                }
            case .audioOnly:
                ZStack {
                    LinearGradient(colors: [Color(hex: 0x171D2B), Color(hex: 0x0F172A)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    VStack(spacing: 10) {
                        Image(systemName: "waveform.circle.fill").font(.system(size: min(width, height) * 0.22)).foregroundStyle(tokens.palette.accent)
                        Text("纯口播模式 · 仅录制麦克风音轨").font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.86))
                    }
                }
            case .screen, .none:
                if let screenCG = model.liveScreenPreviewImage {
                    Image(decorative: screenCG, scale: 1.0)
                        .resizable()
                        .scaledToFit()
                } else {
                    MockMacDesktopPreview()
                        .overlay(alignment: .bottomTrailing) {
                            Text(model.isMacScreenSelected ? "等待屏幕画面…" : "未选采集源")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.8))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.55))
                                .clipShape(Capsule())
                                .padding(8)
                        }
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: Color.black.opacity(0.32), radius: 10, y: 4)
    }

    private func portraitLayer(in canvas: CGSize) -> some View {
        let scale = min(max(model.previewPortraitScale, AppConstants.portraitMinScale), AppConstants.portraitMaxScale)
        let height = max(22, canvas.height * CGFloat(scale))
        let shape = PortraitShapeOption(rawValue: model.previewPortraitShape) ?? .circle
        let width = (shape == .circle) ? height : min(canvas.width * 0.85, height * 4.0 / 3.0)
        let radius: CGFloat = switch shape {
        case .circle: height * 0.5
        case .roundedRect: height * 0.14
        case .rectangle: 0
        }
        let alignment = PortraitCornerOption(rawValue: model.previewPortraitCorner)?.swiftUIAlignment ?? .bottomTrailing
        let isBlur = model.previewPortraitMode == PortraitModeOption.blurBackground.rawValue

        return Group {
            if let camCG = model.liveCameraPreviewImage {
                Image(decorative: camCG, scale: 1.0)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(x: model.previewPortraitMirrored ? -1 : 1, y: 1)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(hex: 0x334155), Color(hex: 0x1E293B)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "person.fill")
                        .font(.system(size: min(width, height) * 0.42))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .scaleEffect(x: model.previewPortraitMirrored ? -1 : 1, y: 1)
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(isBlur ? tokens.palette.accent : Color.white.opacity(0.9), lineWidth: 2)
        )
        .shadow(color: Color.black.opacity(0.45), radius: 8, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .padding(canvas.height * 0.055)
    }

    private var statusOverlay: some View {
        HStack {
            HStack(spacing: 5) {
                Circle()
                    .fill(model.phase.isActiveSession ? Color.red : Color.green)
                    .frame(width: 7, height: 7)
                Text(model.phase.isActiveSession ? model.recordingMode.activePreviewBadge : model.recordingMode.idlePreviewBadge)
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.58))
            .clipShape(Capsule())

            Spacer()

            if allowManualRefresh && model.phase == .idle {
                Button {
                    model.onLivePreviewNeedsRefresh?()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Color.black.opacity(0.58))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("刷新当前屏幕与摄像头预览")
                .accessibilityLabel("刷新预览")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct RecorderPortraitQuickControls: View {

    @Environment(\.designTokens) private var tokens
    let model: RecorderModel

    var body: some View {
        let pipControlsDisabled = !model.isCameraSelected
            || model.recordingMode == .cameraOnly
            || model.previewPortraitMode == PortraitModeOption.off.rawValue

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("背景壁纸").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        ForEach(WallpaperOption.allCases) { option in
                            let selected = model.previewWallpaper == option.rawValue
                            Button {
                                model.previewWallpaper = option.rawValue
                            } label: {
                                VStack(spacing: 4) {
                                    WallpaperView(name: option.rawValue)
                                        .frame(width: 48, height: 28)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .stroke(
                                                    selected ? tokens.palette.accent : tokens.palette.border,
                                                    lineWidth: selected ? 2.2 : 0.75
                                                )
                                        )
                                    Text(option.shortTitle)
                                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? tokens.palette.accent : tokens.palette.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(option.title)
                        }
                    }
                }
                Spacer()
                Toggle("人像镜像", isOn: Bindable(model).previewPortraitMirrored)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .disabled(!model.isCameraSelected)
            }

            Divider()

            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("人像模式").font(.caption).foregroundStyle(.secondary)
                    Picker("人像模式", selection: Bindable(model).previewPortraitMode) {
                        ForEach(PortraitModeOption.allCases) { option in
                            Text(option.shortTitle).tag(option.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .disabled(!model.isCameraSelected)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("人像外形").font(.caption).foregroundStyle(.secondary)
                    Picker("人像外形", selection: Bindable(model).previewPortraitShape) {
                        ForEach(PortraitShapeOption.allCases) { shape in
                            Text(shape.title).tag(shape.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .disabled(pipControlsDisabled)
                }
            }

            Divider()

            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("人像位置").font(.caption).foregroundStyle(.secondary)
                    PortraitPositionMatrix(
                        selection: model.previewPortraitCorner,
                        isDisabled: pipControlsDisabled,
                        onSelect: { model.previewPortraitCorner = $0 }
                    )
                }
                .frame(width: 156)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("人像大小").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((model.previewPortraitScale * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    PortraitSizePresetRow(
                        currentScale: model.previewPortraitScale,
                        isDisabled: pipControlsDisabled,
                        onSelect: { model.previewPortraitScale = $0 }
                    )
                    Slider(
                        value: Bindable(model).previewPortraitScale,
                        in: AppConstants.portraitMinScale...AppConstants.portraitMaxScale,
                        step: 0.02
                    )
                    .disabled(pipControlsDisabled)
                    .accessibilityLabel("人像大小")
                }
            }
        }
        .padding(16)
        .background(tokens.palette.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous)
                .stroke(tokens.palette.border, lineWidth: 0.75)
        )
    }
}

struct LiveFloatingPreviewView: View {

    @Environment(\.designTokens) private var tokens
    let model: RecorderModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(model.phase.isActiveSession ? Color.red : Color.green)
                    .frame(width: 8, height: 8)

                Text(model.phase.isActiveSession ? Timecode.string(us: model.recordedDurationUs) : "桌面实时预监")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Picker("", selection: Bindable(model).floatingPreviewMode) {
                    ForEach(FloatingPreviewMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 132)

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("关闭悬浮预览窗")
            }

            if model.floatingPreviewMode == .composite {
                LiveCompositionPreviewCanvas(model: model, allowManualRefresh: false, cornerRadius: 8)
            } else {
                portraitOnlyView
            }

            Text("录屏隐身窗 · 不会出现在录制的视频画面中")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(tokens.palette.windowBackground)
    }

    private var portraitOnlyView: some View {
        let shape = PortraitShapeOption(rawValue: model.previewPortraitShape) ?? .circle
        let radius: CGFloat = switch shape {
        case .circle: 100
        case .roundedRect: 22
        case .rectangle: 4
        }
        return Group {
            if let camCG = model.liveCameraPreviewImage {
                Image(decorative: camCG, scale: 1.0)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(x: model.previewPortraitMirrored ? -1 : 1, y: 1)
            } else {
                ZStack {
                    Color(hex: 0x1E293B)
                    Image(systemName: model.isCameraSelected ? "video.fill" : "video.slash")
                        .font(.system(size: 36))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .frame(width: shape == .circle ? 186 : 248, height: 186)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.white.opacity(0.85), lineWidth: 2)
        )
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }
}
