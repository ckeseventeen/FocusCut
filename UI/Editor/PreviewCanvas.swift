import SwiftUI

/// 预览舞台与播放控制条（剪辑台主视区）。
///
/// 优先展示 `FrameCanvasRenderer` 产出的真实合成帧（`model.previewFrameImage`）；
/// 骨架夹具无本地视频时展示高保真可交互预览（壁纸 + IDE 代码桌面 / iOS 套壳 + 弹簧缩放 + 光标波纹 + 人像）。
struct PreviewCanvas: View {

    @Environment(\.designTokens) private var tokens
    let model: EditorModel
    @Binding private var isPlaying: Bool

    init(model: EditorModel, isPlaying: Binding<Bool> = .constant(false)) {
        self.model = model
        _isPlaying = isPlaying
    }

    var body: some View {
        VStack(spacing: 0) {
            stage
            Rectangle()
                .fill(tokens.palette.border)
                .frame(height: 1)
            transportBar
        }
        .background(tokens.palette.windowBackground)
    }

    // MARK: - 舞台画布区

    private var stage: some View {
        GeometryReader { proxy in
            let inset = tokens.spacing.m
            let canvas = fitted(in: CGSize(
                width: max(0, proxy.size.width - inset * 2),
                height: max(0, proxy.size.height - inset * 2)
            ))

            ZStack {
                RadialGradient(
                    colors: [tokens.palette.accent.opacity(0.06), .clear],
                    center: .center,
                    startRadius: 20,
                    endRadius: max(canvas.width, 320) * 0.7
                )

                canvasContent(in: canvas)
                    .frame(width: canvas.width, height: canvas.height)
                    .clipShape(RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous)
                            .stroke(
                                model.isPickingZoomTarget ? tokens.palette.warning : tokens.palette.border,
                                lineWidth: model.isPickingZoomTarget ? 2 : 1
                            )
                    )
                    .overlay {
                        if model.isPickingZoomTarget {
                            ZoomTargetPickerOverlay(
                                canvas: canvas,
                                currentTarget: model.previewZoom(atUs: model.playheadUs).target
                            ) { point in
                                model.setActiveZoomTarget(point: point)
                            }
                        }
                    }
                    .shadow(
                        color: tokens.shadow.largeColor,
                        radius: tokens.shadow.largeRadius,
                        x: 0,
                        y: tokens.shadow.largeY
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(inset)
            .background(Color.black.opacity(0.035))
        }
    }

    @ViewBuilder
    private func canvasContent(in canvas: CGSize) -> some View {
        if let frameImage = model.previewFrameImage {
            Image(decorative: frameImage, scale: 1.0)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                WallpaperView(name: model.style.wallpaper, packageRoot: model.package?.root)

                if isAudioOnlyProject {
                    AudioOnlyPreviewCard(
                        canvas: canvas,
                        projectName: model.package?.root.deletingPathExtension().lastPathComponent ?? "纯音频工程",
                        waveformBins: model.waveformBins,
                        cornerFraction: cornerFraction,
                        isCutAtPlayhead: model.timeline.segments.first(where: { $0.range.contains(model.playheadUs) })?.status == .cut
                    )
                } else if isCameraOnlyProject {
                    cameraOnlyStage(in: canvas)
                } else if model.currentLayout == .iosShowcase {
                    iosStage(in: canvas)
                } else {
                    macScreen(in: canvas)
                }

                if showsPortrait {
                    PortraitPreviewBadge(canvas: canvas, style: model.style)
                }

                if model.style.keystrokeOverlayEnabled,
                   let combo = model.cursorState(atUs: model.playheadUs)?.activeKeystroke {
                    KeystrokeOverlayBadge(combo: combo, canvas: canvas)
                }
            }
        }
    }

    // MARK: - 底部播放控制条

    private var transportBar: some View {
        HStack(spacing: tokens.spacing.s) {
            HStack(spacing: tokens.spacing.xs) {
                Button {
                    if let segIdx = model.currentSegmentIndex,
                       model.timeline.segments.indices.contains(segIdx) {
                        model.toggleLayout(segmentID: model.timeline.segments[segIdx].id)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: layoutIcon)
                            .font(.system(size: 11, weight: .semibold))
                        Text(layoutTitle)
                            .font(.system(size: tokens.type.caption, weight: .semibold))
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(tokens.palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tokens.palette.controlBackground)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(tokens.palette.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .help("点击切换当前段落布局")

                if let activeZoom = model.activeZoom {
                    let canZoomIn = activeZoom.scale < AppConstants.zoomMaxScale - 0.001
                    HStack(spacing: 4) {
                        Button {
                            model.selectedZoomID = activeZoom.id
                            model.stepZoomScale(id: activeZoom.id, direction: -1)
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 9, weight: .bold))
                                .frame(width: 16, height: 16)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("缩小缩放倍数（到 1.0× 恢复原大小）")

                        Menu {
                            Button("点击画面设焦点") {
                                model.selectedZoomID = activeZoom.id
                                model.playheadUs = activeZoom.sourceStartUs
                                model.isPickingZoomTarget = true
                            }
                            Divider()
                            ForEach(AppConstants.zoomScalePresets, id: \.self) { scale in
                                Button(String(format: "缩放 %.1f×", scale)) {
                                    model.selectedZoomID = activeZoom.id
                                    model.setZoomScale(id: activeZoom.id, scale: scale)
                                }
                            }
                            Divider()
                            Button("删除缩放（恢复 1.0×）", role: .destructive) {
                                model.deleteZoom(id: activeZoom.id)
                            }
                        } label: {
                            Text(String(format: "%.1f×", activeZoom.scale))
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("选择缩放倍数")

                        Button {
                            model.selectedZoomID = activeZoom.id
                            model.stepZoomScale(id: activeZoom.id, direction: 1)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 9, weight: .bold))
                                .frame(width: 16, height: 16)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canZoomIn)
                        .opacity(canZoomIn ? 1 : 0.4)
                        .help("放大缩放倍数")
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(tokens.palette.warning)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(tokens.palette.warning.opacity(0.14))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(tokens.palette.warning.opacity(0.32), lineWidth: 0.75))
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: tokens.spacing.xs) {
                StudioIconButton(systemImage: "gobackward.5", size: 30, helpText: "后退 5 秒") {
                    model.playheadUs -= 5_000_000
                }

                Button {
                    isPlaying.toggle()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 36, height: 36)
                        .background(tokens.palette.accent)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(isPlaying ? "暂停 (Space)" : "播放 (Space)")

                StudioIconButton(systemImage: "goforward.5", size: 30, helpText: "前进 5 秒") {
                    model.playheadUs += 5_000_000
                }

                StudioIconButton(
                    systemImage: "scope",
                    size: 30,
                    isActive: model.isPickingZoomTarget,
                    helpText: model.isPickingZoomTarget ? "取消画面焦点拾取" : "点击画面设置缩放焦点"
                ) {
                    model.isPickingZoomTarget.toggle()
                }

                StudioIconButton(
                    systemImage: model.isAudioMuted ? "speaker.slash" : "speaker.wave.2",
                    size: 30,
                    isActive: model.isAudioMuted,
                    helpText: model.isAudioMuted ? "取消静音" : "预览静音"
                ) {
                    model.toggleAudioMute()
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 3) {
                Text(Timecode.string(us: model.playheadUs))
                    .foregroundStyle(tokens.palette.textPrimary)
                Text("/")
                    .foregroundStyle(tokens.palette.textWeak)
                Text(Timecode.string(us: model.project.sourceDurationUs))
                    .foregroundStyle(tokens.palette.textSecondary)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .font(.system(size: tokens.type.caption, weight: .medium, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tokens.palette.controlBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(tokens.palette.border, lineWidth: 0.75))
        }
        .padding(.horizontal, tokens.spacing.m)
        .frame(height: 52)
        .background(tokens.palette.chromeBackground)
    }

    // MARK: - 尺寸换算与图层

    private func fitted(in available: CGSize) -> CGSize {
        let ratio = tokens.metrics.previewAspectRatio
        let width = min(available.width, available.height * ratio)
        return CGSize(width: max(0, width), height: max(0, width / ratio))
    }

    private var paddingFraction: CGFloat {
        CGFloat(model.style.paddingPx) / CGFloat(max(1, model.project.canvas.height))
    }

    private var cornerFraction: CGFloat {
        CGFloat(model.style.cornerRadiusPx) / CGFloat(max(1, model.project.canvas.height))
    }

    private func macScreen(in canvas: CGSize) -> some View {
        let inset = canvas.height * paddingFraction
        let zoom = model.previewZoom(atUs: model.playheadUs)
        let corner = canvas.height * cornerFraction
        let screenWidth = max(0, canvas.width - inset * 2)
        let screenHeight = max(0, canvas.height - inset * 2)

        return ZStack(alignment: .topLeading) {
            MockMacDesktopPreview()

            if model.style.cursorEnabled,
               let cursor = model.cursorState(atUs: model.playheadUs) {
                let cx = CGFloat(cursor.x) * screenWidth
                let cy = CGFloat(cursor.y) * screenHeight

                if model.style.clickEffectEnabled, let ripple = cursor.clickRippleProgress {
                    let radius = canvas.height * (0.016 + CGFloat(ripple) * 0.032)
                    Circle()
                        .stroke(tokens.palette.accent.opacity(max(0, 1 - ripple)), lineWidth: 2)
                        .frame(width: radius * 2, height: radius * 2)
                        .position(x: cx, y: cy)
                }

                Image(systemName: "cursorarrow")
                    .font(.system(size: max(12, canvas.height * 0.042), weight: .semibold))
                    .foregroundStyle(Color.white)
                    .shadow(color: .black.opacity(0.65), radius: 2, y: 1)
                    .position(x: cx, y: cy)
            }
        }
        .frame(width: screenWidth, height: screenHeight)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
        .scaleEffect(zoom.scale, anchor: UnitPoint(x: zoom.target.x, y: zoom.target.y))
    }

    private func iosStage(in canvas: CGSize) -> some View {
        let inset = canvas.height * paddingFraction
        let zoom = model.previewZoom(atUs: model.playheadUs)
        return MockIOSDevicePreview(showsBezel: showsBezel)
            .frame(width: max(0, canvas.width - inset * 2), height: max(0, canvas.height - inset * 2))
            .scaleEffect(zoom.scale, anchor: UnitPoint(x: zoom.target.x, y: zoom.target.y))
    }

    private func cameraOnlyStage(in canvas: CGSize) -> some View {
        let inset = canvas.height * paddingFraction
        let corner = canvas.height * cornerFraction
        return ZStack {
            LinearGradient(colors: [Color(hex: 0x1E293B), Color(hex: 0x0F172A)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "person.crop.rectangle.fill")
                .font(.system(size: max(24, canvas.height * 0.16)))
                .foregroundStyle(Color.white.opacity(0.72))
        }
        .frame(width: max(0, canvas.width - inset * 2), height: max(0, canvas.height - inset * 2))
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
    }

    // MARK: - 派生状态

    private var isAudioOnlyProject: Bool {
        !model.project.tracks.isEmpty && !model.project.tracks.contains {
            $0.type == .macScreen || $0.type == .iosScreen || $0.type == .camera
        }
    }

    private var isCameraOnlyProject: Bool {
        !model.project.tracks.contains { $0.type == .macScreen || $0.type == .iosScreen }
            && model.project.tracks.contains { $0.type == .camera }
    }

    private var showsPortrait: Bool {
        !isCameraOnlyProject && !isAudioOnlyProject
            && model.currentLayout == .macWithPip
            && model.style.portraitMode != PortraitModeOption.off.rawValue
    }

    private var showsBezel: Bool {
        !isCameraOnlyProject && model.currentLayout == .iosShowcase && model.style.iosBezelEnabled
    }

    private var layoutIcon: String {
        if isAudioOnlyProject { return "waveform" }
        if isCameraOnlyProject { return "person.crop.rectangle" }
        switch model.currentLayout {
        case .macWithPip: return "macbook"
        case .iosShowcase: return "iphone"
        case nil: return "scissors"
        }
    }

    private var layoutTitle: String {
        if isAudioOnlyProject { return "纯口播" }
        if isCameraOnlyProject { return "人像口播" }
        switch model.currentLayout {
        case .macWithPip: return "Mac + 画中画"
        case .iosShowcase: return "iOS 套壳"
        case nil: return "已剪除"
        }
    }
}
