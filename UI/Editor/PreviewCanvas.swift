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
                            .stroke(tokens.palette.border, lineWidth: 1)
                    )
                    .shadow(
                        color: tokens.shadow.largeColor,
                        radius: tokens.shadow.largeRadius,
                        x: 0,
                        y: tokens.shadow.largeY
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(inset)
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

                if model.currentLayout == .iosShowcase {
                    iosStage(in: canvas)
                } else {
                    macScreen(in: canvas)
                }

                if showsPortrait {
                    portrait(in: canvas)
                }

                if model.style.keystrokeOverlayEnabled,
                   let combo = model.cursorState(atUs: model.playheadUs)?.activeKeystroke {
                    keystrokeOverlay(combo: combo, canvas: canvas)
                }
            }
        }
    }

    // MARK: - 底部播放控制条

    private var transportBar: some View {
        let zoom = model.previewZoom(atUs: model.playheadUs)

        return HStack(spacing: tokens.spacing.s) {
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
                    }
                    .foregroundStyle(tokens.palette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tokens.palette.controlBackground)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(tokens.palette.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .help("点击切换当前段落布局")

                if zoom.scale > 1.02 {
                    HStack(spacing: 3) {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 10, weight: .semibold))
                        Text(String(format: "%.1f×", zoom.scale))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundStyle(tokens.palette.warning)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(tokens.palette.warning.opacity(0.14))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(tokens.palette.warning.opacity(0.32), lineWidth: 0.75))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: tokens.spacing.xs) {
                StudioIconButton(systemImage: "gobackward.5", size: 26, helpText: "后退 5 秒") {
                    model.playheadUs -= 5_000_000
                }

                Button {
                    isPlaying.toggle()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 30, height: 30)
                        .background(tokens.palette.accent)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(isPlaying ? "暂停 (Space)" : "播放 (Space)")

                StudioIconButton(systemImage: "goforward.5", size: 26, helpText: "前进 5 秒") {
                    model.playheadUs += 5_000_000
                }

                StudioIconButton(
                    systemImage: model.isAudioMuted ? "speaker.slash" : "speaker.wave.2",
                    size: 26,
                    isActive: model.isAudioMuted,
                    helpText: model.isAudioMuted ? "取消静音" : "预览静音"
                ) {
                    model.toggleAudioMute()
                }
            }

            HStack(spacing: 3) {
                Text(Timecode.string(us: model.playheadUs))
                    .foregroundStyle(tokens.palette.textPrimary)
                Text("/")
                    .foregroundStyle(tokens.palette.textWeak)
                Text(Timecode.string(us: model.project.sourceDurationUs))
                    .foregroundStyle(tokens.palette.textSecondary)
            }
            .font(.system(size: tokens.type.caption, weight: .medium, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tokens.palette.controlBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(tokens.palette.border, lineWidth: 0.75))
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, tokens.spacing.m)
        .frame(height: 44)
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

    private func portrait(in canvas: CGSize) -> some View {
        let side = canvas.height * 0.23
        let isBlur = model.style.portraitMode == PortraitModeOption.blurBackground.rawValue
        return ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(hex: 0x334155), Color(hex: 0x1E293B)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RadialGradient(
                colors: [Color(hex: 0x60A5FA, opacity: isBlur ? 0.35 : 0.14), .clear],
                center: .top,
                startRadius: 2,
                endRadius: side * 0.7
            )
            Image(systemName: "person.fill")
                .font(.system(size: side * 0.44, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.88))
        }
        .frame(width: side, height: side)
        .clipShape(Circle())
        .overlay(
            Circle().stroke(
                isBlur ? tokens.palette.accent.opacity(0.75) : Color.white.opacity(0.85),
                lineWidth: max(2, canvas.height * 0.008)
            )
        )
        .shadow(color: Color.black.opacity(0.45), radius: 8, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(canvas.height * 0.055)
    }

    private func keystrokeOverlay(combo: String, canvas: CGSize) -> some View {
        Text(combo)
            .font(.system(size: max(12, canvas.height * 0.042), weight: .semibold, design: .monospaced))
            .foregroundStyle(Color.white)
            .padding(.horizontal, tokens.spacing.s)
            .padding(.vertical, tokens.spacing.xxs)
            .background(Color.black.opacity(0.78))
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 1)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, canvas.height * 0.08)
    }

    // MARK: - 派生状态

    private var showsPortrait: Bool {
        model.currentLayout == .macWithPip && model.style.portraitMode != PortraitModeOption.off.rawValue
    }

    private var showsBezel: Bool {
        model.currentLayout == .iosShowcase && model.style.iosBezelEnabled
    }

    private var layoutIcon: String {
        switch model.currentLayout {
        case .macWithPip: return "macbook"
        case .iosShowcase: return "iphone"
        case nil: return "scissors"
        }
    }

    private var layoutTitle: String {
        switch model.currentLayout {
        case .macWithPip: return "Mac + 画中画"
        case .iosShowcase: return "iOS 套壳"
        case nil: return "已剪除"
        }
    }
}
