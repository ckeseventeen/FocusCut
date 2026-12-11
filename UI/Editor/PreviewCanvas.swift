import SwiftUI

/// 预览画布（ui.md §1「剪辑台」中栏）。
///
/// 骨架阶段用形状示意合成结果：壁纸 + 带圆角的屏幕内容 + 人像层 + iOS 套壳，
/// 缩放倍数取自 `EditorModel.previewZoom`。**没有真实画面**——真实合成由 W2 的 T-14 落地。
struct PreviewCanvas: View {

    @Environment(\.designTokens) private var tokens
    @State private var model: EditorModel

    init(model: EditorModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        GeometryReader { proxy in
            let inset = tokens.spacing.s
            let canvas = fitted(in: CGSize(
                width: max(0, proxy.size.width - inset * 2),
                height: max(0, proxy.size.height - inset * 2)
            ))
            ZStack {
                WallpaperView(name: model.style.wallpaper)
                screen(in: canvas)
                if showsPortrait {
                    portrait(in: canvas)
                }
            }
            .frame(width: canvas.width, height: canvas.height)
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous))
            .overlay(alignment: .bottomLeading) { caption }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(inset)
        }
        .background(tokens.palette.windowBackground)
    }

    // MARK: - 尺寸换算

    private func fitted(in available: CGSize) -> CGSize {
        let ratio = tokens.metrics.previewAspectRatio
        let width = min(available.width, available.height * ratio)
        return CGSize(width: max(0, width), height: max(0, width / ratio))
    }

    /// 画布内边距占画布高度的比例。
    private var paddingFraction: CGFloat {
        CGFloat(model.style.paddingPx) / CGFloat(model.project.canvas.height)
    }

    /// 屏幕圆角占画布高度的比例。
    private var cornerFraction: CGFloat {
        CGFloat(model.style.cornerRadiusPx) / CGFloat(model.project.canvas.height)
    }

    // MARK: - 图层

    private func screen(in canvas: CGSize) -> some View {
        let inset = canvas.height * paddingFraction
        let zoom = model.previewZoom(atUs: model.playheadUs)
        let corner = canvas.height * cornerFraction

        return FakeScreenContent()
            .frame(width: max(0, canvas.width - inset * 2), height: max(0, canvas.height - inset * 2))
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .stroke(Color(hex: 0x1D1D1F), lineWidth: showsBezel ? canvas.height * 0.018 : 0)
            )
            .scaleEffect(zoom.scale, anchor: UnitPoint(x: zoom.target.x, y: zoom.target.y))
    }

    private func portrait(in canvas: CGSize) -> some View {
        let side = canvas.height * 0.24
        return Circle()
            .fill(Color(hex: 0x8E8E93))
            .overlay(
                Image(systemName: "person.fill")
                    .font(.system(size: side * 0.45))
                    .foregroundStyle(Color(hex: 0xF5F5F7))
            )
            .frame(width: side, height: side)
            .overlay(Circle().stroke(tokens.palette.cardBackground, lineWidth: canvas.height * 0.008))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(canvas.height * 0.06)
    }

    private var caption: some View {
        HStack(spacing: tokens.spacing.xs) {
            Text(layoutTitle)
                .font(.system(size: tokens.type.caption, weight: .semibold))
            Text(Timecode.string(us: model.playheadUs))
                .font(.system(size: tokens.type.caption, design: .monospaced))
        }
        .foregroundStyle(Color(hex: 0xFFFFFF))
        .padding(.horizontal, tokens.spacing.xs)
        .padding(.vertical, tokens.spacing.xxs)
        .background(Color.black.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
        .padding(tokens.spacing.s)
    }

    // MARK: - 派生状态

    private var showsPortrait: Bool {
        model.currentLayout == .macWithPip && model.style.portraitMode != PortraitModeOption.off.rawValue
    }

    private var showsBezel: Bool {
        model.currentLayout == .iosShowcase && model.style.iosBezelEnabled
    }

    private var layoutTitle: String {
        switch model.currentLayout {
        case .macWithPip: return "Mac + 画中画"
        case .iosShowcase: return "iOS 套壳"
        case nil: return "已剪掉"
        }
    }
}

/// 屏幕内容的示意：几行「代码」。
private struct FakeScreenContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach([0.55, 0.8, 0.7, 0.9, 0.45, 0.75, 0.6], id: \.self) { fraction in
                GeometryReader { proxy in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(hex: 0xF5F5F7).opacity(0.28))
                        .frame(width: proxy.size.width * fraction, height: proxy.size.height)
                }
                .frame(height: 8)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x2C2C2E))
    }
}
