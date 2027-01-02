import Foundation
import CoreGraphics
import CoreText
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 顶部章节进度条渲染器：将 `ChapterGenerator` 产出的章节按成片时间比例绘制到画面顶部，实时跟随播放进度。
enum ChapterProgressOverlay {

    static func draw(
        chapters: [VideoChapter],
        sourceUs: Int64,
        timeline: Timeline,
        canvasSize: CGSize,
        in cg: CGContext
    ) {
        guard !chapters.isEmpty else { return }
        var totalOutUs: Int64 = 0
        for segment in timeline.segments where segment.status == .keep && segment.range.isOrdered {
            totalOutUs += segment.range.durationUs
        }
        guard totalOutUs > 0 else { return }

        let currentOutUs = SubtitleGenerator.mapSourceToOutputUs(sourceUs, timeline: timeline) ?? 0
        var isSorted = true
        for idx in 1..<chapters.count where chapters[idx].outputStartUs < chapters[idx - 1].outputStartUs {
            isSorted = false
            break
        }
        let sorted = isSorted ? chapters : chapters.sorted { $0.outputStartUs < $1.outputStartUs }

        let barH = max(28.0, (canvasSize.height * 0.034).rounded())
        let marginX = max(16.0, (canvasSize.width * 0.028).rounded())
        let marginY = max(12.0, (canvasSize.height * 0.016).rounded())
        let barRect = CGRect(
            x: marginX,
            y: marginY,
            width: max(40, canvasSize.width - marginX * 2),
            height: barH
        )
        let corner = min(10.0, barH * 0.32)

        cg.saveGState()
        // 外层半透明毛玻璃底托
        let outerPath = FrameCanvasPrimitives.clampedRoundedRectPath(barRect, radius: corner)
        cg.setFillColor(CGColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 0.72))
        cg.addPath(outerPath)
        cg.fillPath()
        cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
        cg.setLineWidth(1.0)
        cg.addPath(outerPath)
        cg.strokePath()

        let innerInset: CGFloat = max(3.0, barH * 0.1)
        let gap: CGFloat = sorted.count > 1 ? max(3.0, barH * 0.1) : 0
        let innerRect = barRect.insetBy(dx: innerInset, dy: innerInset)
        let totalGaps = gap * CGFloat(max(0, sorted.count - 1))
        let usableWidth = max(20, innerRect.width - totalGaps)
        let fontSize = max(11.0, min(22.0, innerRect.height * 0.48))
        let segRadius = max(3.0, corner - innerInset * 0.8)

        var xCursor = innerRect.minX
        for (idx, chapter) in sorted.enumerated() {
            let startUs = max(0, min(totalOutUs, chapter.outputStartUs))
            let endUs: Int64 = (idx + 1 < sorted.count)
                ? max(startUs, min(totalOutUs, sorted[idx + 1].outputStartUs))
                : totalOutUs
            let segDur = max(1, endUs - startUs)
            let fraction = CGFloat(segDur) / CGFloat(totalOutUs)
            let segW = (idx == sorted.count - 1)
                ? max(4, innerRect.maxX - xCursor)
                : max(4, usableWidth * fraction)
            let segRect = CGRect(x: xCursor, y: innerRect.minY, width: segW, height: innerRect.height)

            let isPast = currentOutUs >= endUs
            let isActive = currentOutUs >= startUs && currentOutUs < endUs

            let segPath = FrameCanvasPrimitives.clampedRoundedRectPath(segRect, radius: segRadius)
            let baseFill = isPast
                ? CGColor(red: 0.24, green: 0.56, blue: 0.96, alpha: 0.42)
                : CGColor(red: 1, green: 1, blue: 1, alpha: isActive ? 0.16 : 0.08)
            cg.setFillColor(baseFill)
            cg.addPath(segPath)
            cg.fillPath()

            if isActive {
                let progress = CGFloat(max(0, min(segDur, currentOutUs - startUs))) / CGFloat(segDur)
                let fillW = max(segRadius * 2, segRect.width * progress)
                cg.saveGState()
                cg.addPath(segPath)
                cg.clip()
                cg.setFillColor(CGColor(red: 0.22, green: 0.58, blue: 0.98, alpha: 0.88))
                cg.fill(CGRect(x: segRect.minX, y: segRect.minY, width: fillW, height: segRect.height))
                cg.restoreGState()
            }

            if segW >= fontSize * 2.5 {
                let textColor = isActive
                    ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.98)
                    : CGColor(red: 1, green: 1, blue: 1, alpha: isPast ? 0.85 : 0.65)
                drawCenteredLabel(
                    chapter.title,
                    in: segRect.insetBy(dx: max(4, fontSize * 0.4), dy: 0),
                    fontSize: fontSize,
                    bold: isActive,
                    color: textColor,
                    cg: cg
                )
            }

            xCursor += segW + gap
        }
        cg.restoreGState()
    }

    private static func drawCenteredLabel(
        _ title: String,
        in rect: CGRect,
        fontSize: CGFloat,
        bold: Bool,
        color: CGColor,
        cg: CGContext
    ) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, rect.width > 6 else { return }
        let fontName = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
        let font = CTFontCreateWithName(fontName as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        let fullAttr = CFAttributedStringCreate(kCFAllocatorDefault, trimmed as CFString, attrs as CFDictionary)!
        let rawLine = CTLineCreateWithAttributedString(fullAttr)
        let line: CTLine
        let rawBounds = CTLineGetBoundsWithOptions(rawLine, .useOpticalBounds)
        if rawBounds.width > rect.width {
            let ellipsisAttr = CFAttributedStringCreate(kCFAllocatorDefault, "…" as CFString, attrs as CFDictionary)!
            let token = CTLineCreateWithAttributedString(ellipsisAttr)
            line = CTLineCreateTruncatedLine(rawLine, Double(rect.width), .end, token) ?? rawLine
        } else {
            line = rawLine
        }

        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        let drawX = rect.midX - bounds.width * 0.5 - bounds.minX
        let baselineY = rect.midY + bounds.height * 0.5 + bounds.minY
        cg.saveGState()
        cg.clip(to: rect)
        cg.translateBy(x: drawX, y: baselineY)
        cg.scaleBy(x: 1, y: -1)
        cg.textPosition = .zero
        CTLineDraw(line, cg)
        cg.restoreGState()
    }
}
