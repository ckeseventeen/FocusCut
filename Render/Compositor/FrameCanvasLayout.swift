import Foundation
import CoreGraphics
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// `FrameCanvasRenderer` 几何布局辅助（独立拆分以保持单文件 ≤ 400 行）。
enum FrameCanvasLayout {

    static func portraitRect(
        corner: String,
        size: CGSize,
        margin: CGFloat,
        outputSize: CGSize
    ) -> CGRect {
        let rightX = max(margin, outputSize.width - size.width - margin)
        let centerY = max(margin, (outputSize.height - size.height) * 0.5)
        let bottomY = max(margin, outputSize.height - size.height - margin)
        switch corner {
        case "top_left":
            return CGRect(x: margin, y: margin, width: size.width, height: size.height)
        case "top_right":
            return CGRect(x: rightX, y: margin, width: size.width, height: size.height)
        case "center_left":
            return CGRect(x: margin, y: centerY, width: size.width, height: size.height)
        case "center_right":
            return CGRect(x: rightX, y: centerY, width: size.width, height: size.height)
        case "bottom_left":
            return CGRect(x: margin, y: bottomY, width: size.width, height: size.height)
        default:
            return CGRect(x: rightX, y: bottomY, width: size.width, height: size.height)
        }
    }

    static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        let imgAspect = imageSize.width / max(1, imageSize.height)
        let boxAspect = bounds.width / max(1, bounds.height)
        guard abs(imgAspect - boxAspect) > 0.01 else { return bounds }
        let fitW: CGFloat
        let fitH: CGFloat
        if imgAspect > boxAspect {
            fitW = bounds.width
            fitH = fitW / imgAspect
        } else {
            fitH = bounds.height
            fitW = fitH * imgAspect
        }
        // 竖版画布（如 3:4）将横屏内容稍微上移，给底部字幕和人像小窗留出呼吸感空间。
        let yOffset: CGFloat = bounds.height > bounds.width * 1.05
            ? max(bounds.minY, bounds.minY + (bounds.height - fitH) * 0.36)
            : bounds.midY - fitH * 0.5
        return CGRect(
            x: bounds.midX - fitW * 0.5,
            y: yOffset,
            width: fitW,
            height: fitH
        )
    }

    static func applyZoom(_ zoom: EvaluatedZoom, to rect: CGRect) -> CGRect {
        let s = CGFloat(max(1.0, zoom.scale))
        let anchorX = rect.minX + CGFloat(zoom.target.x) * rect.width
        let anchorY = rect.minY + CGFloat(zoom.target.y) * rect.height
        return CGRect(
            x: anchorX - (anchorX - rect.minX) * s,
            y: anchorY - (anchorY - rect.minY) * s,
            width: rect.width * s,
            height: rect.height * s
        )
    }

    /// 极速检测摄像头曝光预热期产生的纯黑帧（8×8 采样，避免把黑帧当人像画进白边圆窗）。
    static func isEffectivelyBlackFrame(_ image: CGImage) -> Bool {
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        cg.interpolationQuality = .low
        cg.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var maxChannel: UInt8 = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let m = max(pixels[i], max(pixels[i + 1], pixels[i + 2]))
            if m > maxChannel { maxChannel = m }
        }
        return maxChannel <= 28
    }
}
