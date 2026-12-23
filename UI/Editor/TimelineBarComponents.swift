import SwiftUI

/// 时间轴子组件：片段视图、缩放块、播放头指针与波形/斜纹绘图原语。
struct TimelineSegmentCard: View {

    @Environment(\.designTokens) private var tokens
    let segment: Segment
    let width: CGFloat
    let height: CGFloat
    let waveformBins: [Float]
    let startFraction: Double
    let endFraction: Double
    let onToggleLayout: () -> Void
    let onToggleCut: () -> Void
    let onSplitAtPlayhead: () -> Void
    let onSeekRatio: (Double) -> Void

    var body: some View {
        if segment.status == .cut {
            cutView
                .contextMenu {
                    Button("恢复此片段", action: onToggleCut)
                }
        } else {
            keepView
                .contextMenu {
                    Button("在播放头切开", action: onSplitAtPlayhead)
                    Button("切换 Mac / iOS 布局", action: onToggleLayout)
                    Divider()
                    Button("剪除此片段", role: .destructive, action: onToggleCut)
                }
        }
    }

    private var keepView: some View {
        let isIOS = segment.layout == .iosShowcase
        let compactBadge = width < 72

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tokens.palette.accent.opacity(0.28), tokens.palette.accent.opacity(0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            WaveformBarsCanvas(
                color: tokens.palette.accent.opacity(0.36),
                count: max(6, Int(width / 5)),
                samples: waveformBins,
                startFraction: startFraction,
                endFraction: endFraction
            )
                .padding(.horizontal, 6)
                .padding(.top, 22)
                .padding(.bottom, 5)

            VStack(alignment: .leading, spacing: 0) {
                Rectangle()
                    .fill(tokens.palette.accent.opacity(0.85))
                    .frame(height: 2)

                HStack(spacing: 6) {
                    if width >= 36 {
                        Button(action: onToggleLayout) {
                            HStack(spacing: 3) {
                                Image(systemName: isIOS ? "iphone" : "macbook")
                                    .font(.system(size: 9, weight: .semibold))
                                if !compactBadge {
                                    Text(isIOS ? "iOS" : "Mac")
                                        .font(.system(size: 10, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                            }
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, compactBadge ? 5 : 6)
                            .padding(.vertical, 2)
                            .background(tokens.palette.accent)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("点击切换该段布局")
                    }

                    if let reason = segment.reason, width > 110 {
                        Text(reason)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(tokens.palette.textPrimary.opacity(0.9))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.top, 5)

                Spacer(minLength: 0)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                .stroke(tokens.palette.accent.opacity(0.42), lineWidth: 1)
        )
        .onTapGesture { location in
            let ratio = min(max(0, location.x / max(1, width)), 1)
            onSeekRatio(Double(ratio))
        }
    }

    private var cutView: some View {
        Button(action: onToggleCut) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                    .fill(tokens.palette.windowBackground.opacity(0.85))

                DiagonalHatchCanvas(color: tokens.palette.textWeak.opacity(0.24))

                HStack(spacing: 4) {
                    Image(systemName: "scissors")
                        .font(.system(size: 9, weight: .semibold))
                    if let reason = segment.reason, width > 72 {
                        Text(reason)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(tokens.palette.textWeak)
                .padding(.horizontal, 7)
                .padding(.top, 7)
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                    .stroke(tokens.palette.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("点击恢复此剪除片段")
    }
}

struct TimelineZoomBlock: View {

    @Environment(\.designTokens) private var tokens
    let zoom: Zoom
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let onSelect: () -> Void
    let onMoveChanged: (CGFloat) -> Void
    let onMoveEnded: () -> Void
    let onResizeLeadingChanged: (CGFloat) -> Void
    let onResizeLeadingEnded: () -> Void
    let onResizeTrailingChanged: (CGFloat) -> Void
    let onResizeTrailingEnded: () -> Void

    var body: some View {
        let warn = tokens.palette.warning
        let showHandles = width >= 44
        let showIcon = width >= 52
        let showLabel = width >= 28
        let edgeHitWidth: CGFloat = width >= 56 ? 8 : 5

        return ZStack {
            HStack(spacing: 3) {
                if showHandles {
                    Capsule()
                        .fill(isSelected ? warn : warn.opacity(0.7))
                        .frame(width: 2.5, height: 14)
                }
                Spacer(minLength: 0)
                if showIcon {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 9, weight: .bold))
                }
                if showLabel {
                    Text(String(format: "%.1f×", zoom.scale))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer(minLength: 0)
                if showHandles {
                    Capsule()
                        .fill(isSelected ? warn : warn.opacity(0.7))
                        .frame(width: 2.5, height: 14)
                }
            }
            .foregroundStyle(tokens.palette.textPrimary)
            .padding(.horizontal, showHandles ? 5 : (showLabel ? 4 : 1))
            .frame(width: width, height: height)
            .background(
                LinearGradient(
                    colors: [warn.opacity(isSelected ? 0.42 : 0.32), warn.opacity(isSelected ? 0.24 : 0.18)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? warn : warn.opacity(0.6), lineWidth: isSelected ? 1.8 : 1)
            )

            HStack(spacing: 0) {
                Color.clear
                    .frame(width: edgeHitWidth, height: height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { onResizeLeadingChanged($0.translation.width) }
                            .onEnded { _ in onResizeLeadingEnded() }
                    )

                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onSelect)
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { onMoveChanged($0.translation.width) }
                            .onEnded { _ in onMoveEnded() }
                    )

                Color.clear
                    .frame(width: edgeHitWidth, height: height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { onResizeTrailingChanged($0.translation.width) }
                            .onEnded { _ in onResizeTrailingEnded() }
                    )
            }
            .frame(width: width, height: height)
        }
        .help(String(format: "缩放 %.1f×", zoom.scale))
    }
}

struct TimelinePlayheadNeedle: View {

    @Environment(\.designTokens) private var tokens
    let height: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: 12, y: 0))
                path.addLine(to: CGPoint(x: 12, y: 6))
                path.addLine(to: CGPoint(x: 6, y: 11))
                path.addLine(to: CGPoint(x: 0, y: 6))
                path.closeSubpath()
            }
            .fill(tokens.palette.recording)
            .frame(width: 12, height: 11)

            Rectangle()
                .fill(tokens.palette.recording)
                .frame(width: 1.5, height: max(0, height - 11))
        }
    }
}

struct WaveformBarsCanvas: View {
    let color: Color
    let count: Int
    var samples: [Float] = []
    var startFraction: Double = 0
    var endFraction: Double = 1

    var body: some View {
        SwiftUI.Canvas { context, size in
            guard count > 0, size.width > 4, size.height > 4 else { return }
            let step = size.width / CGFloat(count)
            let barWidth = max(1.5, step * 0.52)
            let start = min(max(0.0, startFraction), 1.0)
            let end = min(max(start, endFraction), 1.0)
            for idx in 0..<count {
                let amp: Double
                if samples.isEmpty {
                    amp = 0.14
                } else {
                    let localFraction = (Double(idx) + 0.5) / Double(count)
                    let globalFraction = start + (end - start) * localFraction
                    let binIndex = min(samples.count - 1, max(0, Int(globalFraction * Double(samples.count))))
                    amp = max(0.08, Double(samples[binIndex]))
                }
                let barHeight = max(2.5, size.height * amp)
                let rect = CGRect(
                    x: CGFloat(idx) * step,
                    y: size.height - barHeight,
                    width: barWidth,
                    height: barHeight
                )
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
            }
        }
    }
}

struct DiagonalHatchCanvas: View {
    let color: Color

    var body: some View {
        SwiftUI.Canvas { context, size in
            let spacing: CGFloat = 10
            var x: CGFloat = -size.height
            var path = Path()
            while x < size.width + size.height {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            context.stroke(path, with: .color(color), lineWidth: 1)
        }
    }
}
