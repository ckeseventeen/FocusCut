import Foundation
import CoreGraphics
import CoreText
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 静态背景与阴影底板缓存（壁纸 + 留白阴影仅在风格或布局变化时绘制一次，单帧合成零重复开销）。
public final class FrameBackdropCache {
    private var cachedKey: String?
    private var cachedBackdrop: CGImage?
    private var cachedSubtitleKey: String?
    private var cachedSubtitleImage: CGImage?
    private var cachedSubtitleRect: CGRect?

    public private(set) var subtitleCacheHits: Int = 0

    public init() {}

    public func reset() {
        cachedKey = nil
        cachedBackdrop = nil
        cachedSubtitleKey = nil
        cachedSubtitleImage = nil
        cachedSubtitleRect = nil
        subtitleCacheHits = 0
    }

    func cachedSubtitle(for key: String) -> (image: CGImage, rect: CGRect)? {
        guard cachedSubtitleKey == key, let image = cachedSubtitleImage, let rect = cachedSubtitleRect else {
            return nil
        }
        subtitleCacheHits += 1
        return (image, rect)
    }

    func storeSubtitle(_ image: CGImage, key: String, rect: CGRect) {
        cachedSubtitleKey = key
        cachedSubtitleImage = image
        cachedSubtitleRect = rect
    }

    func backdrop(
        size: CGSize,
        style: Style,
        contentRect: CGRect,
        cornerRadius: CGFloat,
        wallpaperImage: CGImage? = nil
    ) -> CGImage? {
        let imgTag = wallpaperImage.map { "\($0.width)x\($0.height)" } ?? "builtin"
        let key = "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))_\(style.wallpaper)_\(imgTag)_\(Int(contentRect.minX.rounded()))_\(Int(contentRect.minY.rounded()))_\(Int(contentRect.width.rounded()))x\(Int(contentRect.height.rounded()))_r\(Int((cornerRadius * 10).rounded()))"
        if cachedKey == key, let cachedBackdrop {
            return cachedBackdrop
        }

        let width = max(2, Int(size.width.rounded()))
        let height = max(2, Int(size.height.rounded()))
        guard let cg = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        FrameCanvasPrimitives.drawWallpaper(named: style.wallpaper, image: wallpaperImage, in: cg, size: size)
        FrameCanvasPrimitives.drawShadow(around: contentRect, cornerRadius: cornerRadius, in: cg)

        let image = cg.makeImage()
        cachedKey = key
        cachedBackdrop = image
        return image
    }
}

/// 合成帧内部绘图原语集合（壁纸、阴影、虚拟屏幕、iOS 套壳、光标波纹、人像占位、按键角标）。
enum FrameCanvasPrimitives {

    static func clampedRoundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let safeW = max(0, rect.width)
        let safeH = max(0, rect.height)
        let safeRect = CGRect(x: rect.origin.x, y: rect.origin.y, width: safeW, height: safeH)
        let r = max(0, min(radius, min(safeW, safeH) * 0.5))
        return CGPath(roundedRect: safeRect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    static func drawCGImageFlipped(_ image: CGImage, in rect: CGRect, cg: CGContext) {
        cg.saveGState()
        cg.translateBy(x: rect.minX, y: rect.maxY)
        cg.scaleBy(x: 1, y: -1)
        cg.draw(image, in: CGRect(origin: .zero, size: rect.size))
        cg.restoreGState()
    }

    static func drawWallpaper(named name: String, image: CGImage? = nil, in cg: CGContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        if let image, image.width > 0, image.height > 0 {
            let imgAspect = CGFloat(image.width) / CGFloat(image.height)
            let boxAspect = size.width / max(1, size.height)
            let drawRect: CGRect
            if imgAspect > boxAspect {
                let drawH = size.height
                let drawW = drawH * imgAspect
                drawRect = CGRect(x: (size.width - drawW) * 0.5, y: 0, width: drawW, height: drawH)
            } else {
                let drawW = size.width
                let drawH = drawW / imgAspect
                drawRect = CGRect(x: 0, y: (size.height - drawH) * 0.5, width: drawW, height: drawH)
            }
            cg.saveGState()
            cg.clip(to: rect)
            drawCGImageFlipped(image, in: drawRect, cg: cg)
            cg.restoreGState()
            return
        }
        if name == "solid_slate" {
            cg.setFillColor(CGColor(red: 0.169, green: 0.188, blue: 0.227, alpha: 1))
            cg.fill(rect)
            return
        }
        let colors: [CGColor] = name == "gradient_warm"
            ? [CGColor(red: 0.965, green: 0.851, blue: 0.722, alpha: 1),
               CGColor(red: 0.910, green: 0.553, blue: 0.404, alpha: 1)]
            : [CGColor(red: 0.106, green: 0.165, blue: 0.290, alpha: 1),
               CGColor(red: 0.231, green: 0.118, blue: 0.329, alpha: 1)]
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors as CFArray,
            locations: [0, 1]
        ) else { return }
        cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
    }

    static func drawShadow(around rect: CGRect, cornerRadius: CGFloat, in cg: CGContext) {
        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: -rect.height * 0.012),
            blur: rect.height * 0.035,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
        )
        cg.setFillColor(CGColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1))
        cg.addPath(clampedRoundedRectPath(rect, radius: cornerRadius))
        cg.fillPath()
        cg.restoreGState()
    }

    static func drawSyntheticCodeScreen(in rect: CGRect, cg: CGContext, isIOS: Bool) {
        cg.setFillColor(CGColor(red: 0.173, green: 0.173, blue: 0.180, alpha: 1))
        cg.fill(rect)

        let fractions: [CGFloat] = isIOS ? [0.6, 0.8, 0.5, 0.72] : [0.48, 0.75, 0.65, 0.82, 0.40, 0.70, 0.58]
        let pad = rect.width * 0.05
        let barHeight = max(4, rect.height * 0.022)
        let gap = barHeight * 1.6

        for (index, frac) in fractions.enumerated() {
            let y = rect.minY + pad + CGFloat(index) * (barHeight + gap)
            let w = (rect.width - pad * 2) * frac
            let barRect = CGRect(x: rect.minX + pad, y: y, width: w, height: barHeight)
            cg.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 0.25))
            cg.addPath(clampedRoundedRectPath(barRect, radius: barHeight * 0.4))
            cg.fillPath()
        }
    }

    /// 纯音频导入工程（无视觉轨）时的优雅声波舞台画布，避免误用假代码桌面。
    static func drawAudioOnlyCard(in rect: CGRect, sourceUs: Int64, cg: CGContext) {
        cg.setFillColor(CGColor(red: 0.11, green: 0.13, blue: 0.18, alpha: 1))
        cg.fill(rect)

        let barCount = 28
        let totalBarAreaW = rect.width * 0.56
        let step = totalBarAreaW / CGFloat(barCount)
        let barW = max(3.0, step * 0.52)
        let maxBarH = rect.height * 0.34
        let startX = rect.midX - totalBarAreaW * 0.5
        let phase = Double(sourceUs) / 250_000.0

        for idx in 0..<barCount {
            let wave = 0.25 + 0.75 * abs(sin(Double(idx) * 0.45 + phase) * cos(Double(idx) * 0.21))
            let barH = max(rect.height * 0.04, maxBarH * CGFloat(wave))
            let barRect = CGRect(
                x: startX + CGFloat(idx) * step,
                y: rect.midY - barH * 0.5,
                width: barW,
                height: barH
            )
            cg.setFillColor(CGColor(red: 0.28, green: 0.56, blue: 1.0, alpha: 0.85))
            cg.addPath(clampedRoundedRectPath(barRect, radius: barW * 0.5))
            cg.fillPath()
        }
    }

    static func drawIOSBezel(around rect: CGRect, cornerRadius: CGFloat, in cg: CGContext) {
        let bezelWidth = max(6.0, rect.height * 0.018)
        cg.saveGState()
        cg.setStrokeColor(CGColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1))
        cg.setLineWidth(bezelWidth)
        cg.addPath(clampedRoundedRectPath(rect, radius: cornerRadius))
        cg.strokePath()

        let islandWidth = rect.width * 0.24
        let islandHeight = max(6.0, rect.height * 0.022)
        let islandRect = CGRect(
            x: rect.midX - islandWidth * 0.5,
            y: rect.minY + bezelWidth * 1.1,
            width: islandWidth,
            height: islandHeight
        )
        cg.setFillColor(CGColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1))
        cg.addPath(clampedRoundedRectPath(islandRect, radius: islandHeight * 0.5))
        cg.fillPath()
        cg.restoreGState()
    }

    static func drawCursorArrow(at point: CGPoint, baseHeight: CGFloat, in cg: CGContext) {
        let scale = max(0.8, baseHeight / 720.0)
        cg.saveGState()
        cg.translateBy(x: point.x, y: point.y)
        cg.scaleBy(x: scale, y: scale)

        let path = CGMutablePath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 0, y: 20))
        path.addLine(to: CGPoint(x: 5.5, y: 15.5))
        path.addLine(to: CGPoint(x: 9.5, y: 23.5))
        path.addLine(to: CGPoint(x: 12.8, y: 22))
        path.addLine(to: CGPoint(x: 8.8, y: 14))
        path.addLine(to: CGPoint(x: 15, y: 14))
        path.closeSubpath()

        cg.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1))
        cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        cg.setLineWidth(1.8)
        cg.addPath(path)
        cg.drawPath(using: .fillStroke)
        cg.restoreGState()
    }

    static func drawClickRipple(at point: CGPoint, progress: Double, baseHeight: CGFloat, in cg: CGContext) {
        let radius = baseHeight * (0.012 + CGFloat(progress) * 0.032)
        let alpha = max(0, 1.0 - progress) * 0.85
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        cg.saveGState()
        cg.setStrokeColor(CGColor(red: 0.039, green: 0.518, blue: 1.0, alpha: alpha))
        cg.setLineWidth(max(2.0, baseHeight * 0.004))
        cg.strokeEllipse(in: rect)
        cg.restoreGState()
    }

    static func drawPlaceholderPortrait(in rect: CGRect, cg: CGContext) {
        cg.saveGState()
        cg.setFillColor(CGColor(red: 0.557, green: 0.557, blue: 0.576, alpha: 1))
        cg.fillEllipse(in: rect)
        let lineWidth = max(2.0, rect.width * 0.03)
        cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
        cg.setLineWidth(lineWidth)
        cg.strokeEllipse(in: rect.insetBy(dx: lineWidth * 0.5, dy: lineWidth * 0.5))
        cg.restoreGState()
    }

    static func drawKeystrokePill(combo: String, canvasSize: CGSize, in cg: CGContext) {
        let fontSize = max(16.0, canvasSize.height * 0.032)
        let font = CTFontCreateWithName("SFMono-Semibold" as CFString, fontSize, nil)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        ]
        let attr = CFAttributedStringCreate(kCFAllocatorDefault, combo as CFString, attributes as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        let padX = fontSize * 0.75
        let padY = fontSize * 0.45
        let pillW = bounds.width + padX * 2
        let pillH = bounds.height + padY * 2
        let pillRect = CGRect(
            x: (canvasSize.width - pillW) * 0.5,
            y: canvasSize.height - pillH - canvasSize.height * 0.08,
            width: pillW,
            height: pillH
        )

        cg.saveGState()
        cg.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 0.82))
        cg.addPath(clampedRoundedRectPath(pillRect, radius: pillH * 0.45))
        cg.fillPath()
        cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.24))
        cg.setLineWidth(1.5)
        cg.addPath(clampedRoundedRectPath(pillRect, radius: pillH * 0.45))
        cg.strokePath()

        cg.translateBy(x: pillRect.minX + padX - bounds.minX, y: pillRect.maxY - padY + bounds.minY)
        cg.scaleBy(x: 1, y: -1)
        cg.textPosition = .zero
        CTLineDraw(line, cg)
        cg.restoreGState()
    }
}
