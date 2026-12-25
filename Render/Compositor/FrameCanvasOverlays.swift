import Foundation
import CoreGraphics
import CoreImage
import CoreText
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 画面叠加原语：源像素级隐私打码（马赛克 / 模糊 / 纯色）与成片字幕烧录胶囊。
enum FrameCanvasOverlays {

    /// 在 `zoomedRect` 坐标系内绘制当前源时间命中的全部隐私打码区域（缩放推近时严丝合缝跟随）。
    static func drawRedactions(
        _ regions: [RedactionRegion],
        sourceUs: Int64,
        primaryImage: CGImage?,
        zoomedRect: CGRect,
        context: CIContext,
        in cg: CGContext
    ) {
        for region in regions where region.isValid && region.range.contains(sourceUs) {
            let destRect = CGRect(
                x: zoomedRect.minX + CGFloat(region.x) * zoomedRect.width,
                y: zoomedRect.minY + CGFloat(region.y) * zoomedRect.height,
                width: CGFloat(region.width) * zoomedRect.width,
                height: CGFloat(region.height) * zoomedRect.height
            )
            guard destRect.width >= 2, destRect.height >= 2 else { continue }

            switch region.style {
            case .solid:
                drawSolidMask(in: destRect, cg: cg)
            case .mosaic:
                if let primaryImage, let cropped = cropNormalized(region, from: primaryImage) {
                    drawMosaic(cropped, in: destRect, cg: cg)
                } else {
                    drawSolidMask(in: destRect, cg: cg)
                }
            case .blur:
                if let primaryImage,
                   let cropped = cropNormalized(region, from: primaryImage),
                   let blurred = blurImage(cropped, context: context) {
                    cg.saveGState()
                    cg.addPath(FrameCanvasPrimitives.clampedRoundedRectPath(destRect, radius: 6))
                    cg.clip()
                    FrameCanvasPrimitives.drawCGImageFlipped(blurred, in: destRect, cg: cg)
                    cg.restoreGState()
                } else {
                    drawSolidMask(in: destRect, cg: cg)
                }
            }
        }
    }

    /// 在底部安全区绘制居中成片字幕胶囊（若同时显示快捷键角标，自动上移避让）。
    static func drawSubtitleBanner(
        text: String,
        canvasSize: CGSize,
        hasKeystrokePill: Bool,
        in cg: CGContext
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let fontSize = max(18.0, canvasSize.height * 0.036)
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
        let maxTextWidth = canvasSize.width * 0.78
        let lines = wrapLines(trimmed, font: font, maxWidth: maxTextWidth, maxLines: 2)
        guard !lines.isEmpty else { return }

        let ctLines: [(CTLine, CGRect)] = lines.map { textLine in
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1)
            ]
            let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, textLine as CFString, attrs as CFDictionary)!
            let ctLine = CTLineCreateWithAttributedString(attrStr)
            let bounds = CTLineGetBoundsWithOptions(ctLine, .useOpticalBounds)
            return (ctLine, bounds)
        }

        let lineSpacing = fontSize * 0.25
        let padX = fontSize * 0.7
        let padY = fontSize * 0.38
        let maxLineW = ctLines.map { $0.1.width }.max() ?? 0
        let totalTextH = ctLines.reduce(0.0) { $0 + $1.1.height } + CGFloat(max(0, ctLines.count - 1)) * lineSpacing
        let boxW = min(canvasSize.width * 0.88, maxLineW + padX * 2)
        let boxH = totalTextH + padY * 2
        let bottomMargin = hasKeystrokePill ? canvasSize.height * 0.165 : canvasSize.height * 0.065
        let boxRect = CGRect(
            x: (canvasSize.width - boxW) * 0.5,
            y: max(canvasSize.height * 0.05, canvasSize.height - boxH - bottomMargin),
            width: boxW,
            height: boxH
        )

        cg.saveGState()
        cg.setFillColor(CGColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 0.78))
        cg.addPath(FrameCanvasPrimitives.clampedRoundedRectPath(boxRect, radius: min(16, boxH * 0.32)))
        cg.fillPath()
        cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
        cg.setLineWidth(1.0)
        cg.addPath(FrameCanvasPrimitives.clampedRoundedRectPath(boxRect, radius: min(16, boxH * 0.32)))
        cg.strokePath()

        var yCursor = boxRect.minY + padY
        for (ctLine, bounds) in ctLines {
            let drawX = boxRect.midX - bounds.width * 0.5 - bounds.minX
            let baselineY = yCursor + bounds.height + bounds.minY
            cg.saveGState()
            cg.translateBy(x: drawX, y: baselineY)
            cg.scaleBy(x: 1, y: -1)
            cg.textPosition = .zero
            CTLineDraw(ctLine, cg)
            cg.restoreGState()
            yCursor += bounds.height + lineSpacing
        }
        cg.restoreGState()
    }

    // MARK: - 内部实现

    private static func drawSolidMask(in rect: CGRect, cg: CGContext) {
        cg.saveGState()
        cg.setFillColor(CGColor(red: 0.06, green: 0.065, blue: 0.08, alpha: 0.96))
        let path = FrameCanvasPrimitives.clampedRoundedRectPath(rect, radius: min(6, min(rect.width, rect.height) * 0.2))
        cg.addPath(path)
        cg.fillPath()
        cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
        cg.setLineWidth(1.0)
        cg.addPath(path)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func cropNormalized(_ region: RedactionRegion, from image: CGImage) -> CGImage? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        guard w >= 2, h >= 2 else { return nil }
        let pixelRect = CGRect(
            x: (CGFloat(region.x) * w).rounded(.down),
            y: (CGFloat(region.y) * h).rounded(.down),
            width: max(2, (CGFloat(region.width) * w).rounded(.up)),
            height: max(2, (CGFloat(region.height) * h).rounded(.up))
        ).intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !pixelRect.isNull, pixelRect.width >= 2, pixelRect.height >= 2 else { return nil }
        return image.cropping(to: pixelRect)
    }

    private static func drawMosaic(_ cropped: CGImage, in destRect: CGRect, cg: CGContext) {
        let blockTarget = max(12.0, min(destRect.width, destRect.height) / 5.0)
        let cellsW = max(2, min(48, Int((destRect.width / blockTarget).rounded(.up))))
        let cellsH = max(2, min(32, Int((destRect.height / blockTarget).rounded(.up))))
        guard let tiny = CGContext(
            data: nil,
            width: cellsW,
            height: cellsH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            drawSolidMask(in: destRect, cg: cg)
            return
        }
        tiny.interpolationQuality = .low
        tiny.draw(cropped, in: CGRect(x: 0, y: 0, width: cellsW, height: cellsH))
        guard let mosaicImage = tiny.makeImage() else {
            drawSolidMask(in: destRect, cg: cg)
            return
        }
        cg.saveGState()
        cg.addPath(FrameCanvasPrimitives.clampedRoundedRectPath(destRect, radius: 4))
        cg.clip()
        cg.interpolationQuality = .none
        FrameCanvasPrimitives.drawCGImageFlipped(mosaicImage, in: destRect, cg: cg)
        cg.restoreGState()
    }

    private static func blurImage(_ cropped: CGImage, context: CIContext) -> CGImage? {
        let input = CIImage(cgImage: cropped)
        let radius = max(10.0, min(Double(cropped.width), Double(cropped.height)) * 0.16)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage else { return nil }
        return context.createCGImage(output, from: input.extent)
    }

    private static func wrapLines(_ text: String, font: CTFont, maxWidth: CGFloat, maxLines: Int) -> [String] {
        var lines: [String] = []
        var remaining = Substring(text)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font]

        while !remaining.isEmpty && lines.count < maxLines {
            let str = String(remaining)
            let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, str as CFString, attrs as CFDictionary)!
            let typesetter = CTTypesetterCreateWithAttributedString(attrStr)
            let suggestedCount = CTTypesetterSuggestLineBreak(typesetter, 0, Double(maxWidth))
            let take = max(1, suggestedCount)
            let utf16End = str.utf16.index(str.utf16.startIndex, offsetBy: min(take, str.utf16.count), limitedBy: str.utf16.endIndex) ?? str.utf16.endIndex
            let endIdx = utf16End.samePosition(in: str) ?? str.index(after: str.startIndex)
            var piece = String(str[..<endIdx]).trimmingCharacters(in: .whitespaces)
            let nextRemaining = str[endIdx...].trimmingCharacters(in: .whitespaces)
            if lines.count == maxLines - 1 && !nextRemaining.isEmpty {
                piece = String(piece.dropLast(piece.count > 1 ? 1 : 0)) + "…"
                lines.append(piece)
                break
            }
            lines.append(piece)
            remaining = Substring(nextRemaining)
        }
        return lines
    }
}
