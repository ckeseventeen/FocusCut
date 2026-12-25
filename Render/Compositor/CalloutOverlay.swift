import Foundation
import CoreGraphics
import CoreText
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// UI 高亮标注框叠加渲染器（在 `zoomedRect` 源坐标系内绘制，缩放推近时同步跟随）。
enum CalloutOverlay {

    static func draw(
        _ callouts: [CalloutAnnotation],
        sourceUs: Int64,
        zoomedRect: CGRect,
        visibleBounds: CGRect,
        canvasSize: CGSize,
        in cg: CGContext
    ) {
        for item in callouts where item.isValid && item.range.contains(sourceUs) {
            let rect = CGRect(
                x: zoomedRect.minX + CGFloat(item.x) * zoomedRect.width,
                y: zoomedRect.minY + CGFloat(item.y) * zoomedRect.height,
                width: CGFloat(item.width) * zoomedRect.width,
                height: CGFloat(item.height) * zoomedRect.height
            )
            guard rect.width >= 4, rect.height >= 4 else { continue }

            let accent = parseColor(hex: item.colorHex)
            let lineWidth = max(2.5, canvasSize.height * 0.0038)
            let radius = min(14.0, min(rect.width, rect.height) * 0.22)
            let boxPath = FrameCanvasPrimitives.clampedRoundedRectPath(rect, radius: radius)

            cg.saveGState()
            if item.style == .highlightBox {
                // 半透明高光填色 + 发光描边
                cg.setFillColor(accent.copy(alpha: 0.14) ?? accent)
                cg.addPath(boxPath)
                cg.fillPath()

                cg.setShadow(
                    offset: .zero,
                    blur: max(8.0, canvasSize.height * 0.014),
                    color: accent.copy(alpha: 0.75) ?? accent
                )
                cg.setStrokeColor(accent)
                cg.setLineWidth(lineWidth)
                cg.addPath(boxPath)
                cg.strokePath()
            } else {
                cg.setFillColor(accent.copy(alpha: 0.92) ?? accent)
                cg.addPath(boxPath)
                cg.fillPath()
            }
            cg.restoreGState()

            let label = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty {
                drawBadgeLabel(label, anchoredTo: rect, accent: accent, visibleBounds: visibleBounds, canvasSize: canvasSize, in: cg)
            }
        }
    }

    private static func drawBadgeLabel(
        _ text: String,
        anchoredTo targetRect: CGRect,
        accent: CGColor,
        visibleBounds: CGRect,
        canvasSize: CGSize,
        in cg: CGContext
    ) {
        let fontSize = max(13.0, min(28.0, canvasSize.height * 0.022))
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        let padX = fontSize * 0.65
        let padY = fontSize * 0.34
        let pillW = bounds.width + padX * 2
        let pillH = bounds.height + padY * 2
        let gap = max(6.0, fontSize * 0.35)

        let minX = visibleBounds.minX + 10.0
        let maxX = max(minX, visibleBounds.maxX - pillW - 10.0)
        let preferredY = targetRect.minY - pillH - gap
        let y = preferredY >= visibleBounds.minY + 10.0
            ? preferredY
            : min(visibleBounds.maxY - pillH - 10.0, targetRect.maxY + gap)
        let x = max(minX, min(maxX, targetRect.midX - pillW * 0.5))
        let pillRect = CGRect(x: x, y: y, width: pillW, height: pillH)
        let pillPath = FrameCanvasPrimitives.clampedRoundedRectPath(pillRect, radius: pillH * 0.42)

        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
        cg.setFillColor(CGColor(red: 0.07, green: 0.09, blue: 0.14, alpha: 0.92))
        cg.addPath(pillPath)
        cg.fillPath()
        cg.setStrokeColor(accent)
        cg.setLineWidth(1.5)
        cg.addPath(pillPath)
        cg.strokePath()

        let drawX = pillRect.midX - bounds.width * 0.5 - bounds.minX
        let baselineY = pillRect.midY + bounds.height * 0.5 + bounds.minY
        cg.translateBy(x: drawX, y: baselineY)
        cg.scaleBy(x: 1, y: -1)
        cg.textPosition = .zero
        CTLineDraw(line, cg)
        cg.restoreGState()
    }

    private static func parseColor(hex: String) -> CGColor {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else {
            return CGColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
        }
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        return CGColor(red: r, green: g, blue: b, alpha: 1.0)
    }
}
