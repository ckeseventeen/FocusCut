import Foundation
import CoreImage
import CoreGraphics
import Vision
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// Vision 人像分割与背景虚化 / 圆形画中画处理（spec.md §7.2 / T-17）。
public enum PortraitSegmenter {

    public enum Quality: Sendable {
        case preview
        case exportAccurate
    }

    /// 对摄像头帧执行人像分割（`blur_background`）或圆形裁剪（`circle`），返回可直接合成的正方形 `CGImage`。
    public static func renderPortrait(
        cameraImage: CGImage,
        mode: String,
        quality: Quality,
        sidePx: Int,
        context: CIContext
    ) -> CGImage? {
        guard mode != "off", sidePx > 4 else { return nil }

        let side = CGFloat(sidePx)
        let sourceCI = CIImage(cgImage: cameraImage)
        let cropped = centerSquare(sourceCI, targetSide: side)

        let composited: CIImage
        if mode == "blur_background",
           let maskCI = generatePersonMask(from: cropped, quality: quality, targetExtent: cropped.extent) {
            let blurred = cropped
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(12.0, side * 0.08)])
                .cropped(to: cropped.extent)

            let blend = CIFilter(name: "CIBlendWithMask")
            blend?.setValue(cropped, forKey: kCIInputImageKey)
            blend?.setValue(blurred, forKey: kCIInputBackgroundImageKey)
            blend?.setValue(maskCI, forKey: kCIInputMaskImageKey)
            composited = blend?.outputImage?.cropped(to: cropped.extent) ?? cropped
        } else {
            composited = cropped
        }

        guard let flatImage = context.createCGImage(composited, from: cropped.extent) else {
            return nil
        }
        return clipCircleWithBorder(image: flatImage, side: side)
    }

    private static func centerSquare(_ image: CIImage, targetSide: CGFloat) -> CIImage {
        let extent = image.extent
        let minSide = min(extent.width, extent.height)
        guard minSide > 0 else { return image }

        let cropOriginX = extent.minX + (extent.width - minSide) * 0.5
        let cropOriginY = extent.minY + (extent.height - minSide) * 0.5
        let square = image
            .cropped(to: CGRect(x: cropOriginX, y: cropOriginY, width: minSide, height: minSide))
            .transformed(by: CGAffineTransform(translationX: -cropOriginX, y: -cropOriginY))

        let scale = targetSide / minSide
        return square
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .cropped(to: CGRect(x: 0, y: 0, width: targetSide, height: targetSide))
    }

    private static func generatePersonMask(
        from image: CIImage,
        quality: Quality,
        targetExtent: CGRect
    ) -> CIImage? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = (quality == .exportAccurate) ? .accurate : .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let pixelBuffer = request.results?.first?.pixelBuffer else { return nil }
            let mask = CIImage(cvPixelBuffer: pixelBuffer)
            let sx = targetExtent.width / max(1, mask.extent.width)
            let sy = targetExtent.height / max(1, mask.extent.height)
            return mask
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .cropped(to: targetExtent)
        } catch {
            return nil
        }
    }

    private static func clipCircleWithBorder(image: CGImage, side: CGFloat) -> CGImage? {
        let intSide = max(4, Int(side.rounded()))
        guard let cg = CGContext(
            data: nil,
            width: intSide,
            height: intSide,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let rect = CGRect(x: 0, y: 0, width: CGFloat(intSide), height: CGFloat(intSide))
        cg.saveGState()
        cg.addEllipse(in: rect)
        cg.clip()
        cg.draw(image, in: rect)
        cg.restoreGState()

        let lineWidth = max(2.0, CGFloat(intSide) * 0.025)
        cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
        cg.setLineWidth(lineWidth)
        cg.strokeEllipse(in: rect.insetBy(dx: lineWidth * 0.5, dy: lineWidth * 0.5))
        return cg.makeImage()
    }
}
