import SwiftUI

/// 预览舞台叠加层：缩放焦点拾取十字线、纯音频占位卡、人像画中画占位与快捷键角标。
struct ZoomTargetPickerOverlay: View {

    @Environment(\.designTokens) private var tokens
    let canvas: CGSize
    let currentTarget: TargetPoint
    let onPickTarget: (TargetPoint) -> Void

    var body: some View {
        let targetX = CGFloat(currentTarget.x) * canvas.width
        let targetY = CGFloat(currentTarget.y) * canvas.height

        return ZStack(alignment: .top) {
            Color.black.opacity(0.08)

            Circle()
                .stroke(tokens.palette.warning, lineWidth: 2)
                .background(Circle().fill(tokens.palette.warning.opacity(0.18)))
                .frame(width: 24, height: 24)
                .overlay(
                    Circle()
                        .fill(tokens.palette.warning)
                        .frame(width: 5, height: 5)
                )
                .position(x: targetX, y: targetY)

            HStack(spacing: 6) {
                Image(systemName: "scope")
                    .font(.system(size: 11, weight: .semibold))
                Text("点击画面设置放大焦点")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.72))
            .clipShape(Capsule())
            .padding(.top, 10)
        }
        .frame(width: canvas.width, height: canvas.height)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            let nx = Double(min(max(0, location.x / max(1, canvas.width)), 1))
            let ny = Double(min(max(0, location.y / max(1, canvas.height)), 1))
            onPickTarget(TargetPoint(x: nx, y: ny))
        }
    }
}

struct AudioOnlyPreviewCard: View {

    @Environment(\.designTokens) private var tokens
    let canvas: CGSize
    let projectName: String
    let waveformBins: [Float]
    let cornerFraction: CGFloat
    let isCutAtPlayhead: Bool

    var body: some View {
        let cardW = canvas.width * 0.54
        let cardH = canvas.height * 0.42
        return VStack(spacing: 12) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: max(28, cardH * 0.28)))
                .foregroundStyle(tokens.palette.accent)
            Text(projectName)
                .font(.system(size: max(13, cardH * 0.1), weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(1)
            WaveformBarsCanvas(
                color: tokens.palette.accent.opacity(0.85),
                count: 28,
                samples: waveformBins
            )
            .frame(width: cardW * 0.72, height: max(20, cardH * 0.24))
            Text(isCutAtPlayhead ? "纯音频工程 · 跳过片段" : "纯音频工程")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.7))
        }
        .frame(width: cardW, height: cardH)
        .background(Color(hex: 0x0F172A).opacity(0.88))
        .clipShape(RoundedRectangle(cornerRadius: max(12, canvas.height * cornerFraction), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: max(12, canvas.height * cornerFraction), style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 14, y: 6)
    }
}

struct PortraitPreviewBadge: View {

    @Environment(\.designTokens) private var tokens
    let canvas: CGSize
    let style: Style

    var body: some View {
        let clampedScale = min(max(style.portraitScale, AppConstants.portraitMinScale), AppConstants.portraitMaxScale)
        let height = canvas.height * CGFloat(clampedScale)
        let shape = PortraitShapeOption(rawValue: style.portraitShape) ?? .circle
        let width = (shape == .circle) ? height : min(canvas.width * 0.85, height * 4.0 / 3.0)
        let cornerRadius: CGFloat = switch shape {
        case .circle: height * 0.5
        case .roundedRect: height * 0.14
        case .rectangle: 0
        }
        let alignment = PortraitCornerOption(rawValue: style.portraitCorner)?.swiftUIAlignment ?? .bottomTrailing
        let isBlur = style.portraitMode == PortraitModeOption.blurBackground.rawValue
        let borderWidth = max(2, canvas.height * 0.008)

        return ZStack {
            LinearGradient(
                colors: [Color(hex: 0x334155), Color(hex: 0x1E293B)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(hex: 0x60A5FA, opacity: isBlur ? 0.35 : 0.14), .clear],
                center: .top,
                startRadius: 2,
                endRadius: max(width, height) * 0.7
            )
            Image(systemName: "person.fill")
                .font(.system(size: min(width, height) * 0.44, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.88))
                .scaleEffect(x: style.portraitMirrored ? -1 : 1, y: 1)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    isBlur ? tokens.palette.accent.opacity(0.75) : Color.white.opacity(0.85),
                    lineWidth: borderWidth
                )
        )
        .shadow(color: Color.black.opacity(0.45), radius: 10, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .padding(canvas.height * 0.055)
    }
}

struct KeystrokeOverlayBadge: View {

    @Environment(\.designTokens) private var tokens
    let combo: String
    let canvas: CGSize

    var body: some View {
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
}

struct CameraOnlyPreviewStage: View {

    let canvas: CGSize
    let paddingFraction: CGFloat
    let cornerFraction: CGFloat

    var body: some View {
        let inset = canvas.height * paddingFraction
        let corner = canvas.height * cornerFraction
        return ZStack {
            LinearGradient(
                colors: [Color(hex: 0x1E293B), Color(hex: 0x0F172A)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "person.crop.rectangle.fill")
                .font(.system(size: max(24, canvas.height * 0.16)))
                .foregroundStyle(Color.white.opacity(0.72))
        }
        .frame(width: max(0, canvas.width - inset * 2), height: max(0, canvas.height - inset * 2))
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
    }
}
