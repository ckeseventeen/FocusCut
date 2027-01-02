import Foundation
import CoreImage
import CoreGraphics
import Vision
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// Vision 人像分割与多形状/镜像画中画处理（circle / rounded_rect / rectangle + 水平镜像）。
public enum PortraitSegmenter {

    public enum Quality: Sendable, Equatable, Hashable {
        case preview
        case exportAccurate
    }

    public static func renderPortrait(
        cameraImage: CGImage,
        mode: String,
        quality: Quality,
        sidePx: Int,
        context: CIContext
    ) -> CGImage? {
        renderPortrait(
            cameraImage: cameraImage,
            mode: mode,
            shape: "circle",
            mirrored: false,
            quality: quality,
            targetSize: CGSize(width: sidePx, height: sidePx),
            context: context
        )
    }

    /// 对摄像头帧执行裁剪、可选水平镜像、可选自然磨皮（不瘦脸）、背景虚化与外框裁剪（圆形 / 圆角矩形 / 直角矩形）。
    public static func renderPortrait(
        cameraImage: CGImage,
        mode: String,
        shape: String = "circle",
        mirrored: Bool = false,
        beautyEnabled: Bool = false,
        quality: Quality,
        targetSize: CGSize,
        context: CIContext,
        cache: PortraitRenderCache? = nil
    ) -> CGImage? {
        guard mode != "off", targetSize.width > 4, targetSize.height > 4 else { return nil }
        let targetPx = CGSize(
            width: CGFloat(max(4, Int(targetSize.width.rounded()))),
            height: CGFloat(max(4, Int(targetSize.height.rounded())))
        )
        if let cached = cache?.cachedPortrait(
            for: cameraImage,
            isFullFrame: false,
            mode: mode,
            shape: shape,
            mirrored: mirrored,
            beautyEnabled: beautyEnabled,
            quality: quality,
            targetSize: targetPx
        ) {
            return cached
        }
        guard let flatImage = composePortrait(
            cameraImage: cameraImage,
            blurBackground: mode == "blur_background",
            mirrored: mirrored,
            beautyEnabled: beautyEnabled,
            quality: quality,
            targetPx: targetPx,
            context: context,
            cache: cache
        ), let result = clipWithBorder(image: flatImage, size: targetPx, shape: shape) else {
            return nil
        }
        cache?.storePortrait(
            result,
            for: cameraImage,
            isFullFrame: false,
            mode: mode,
            shape: shape,
            mirrored: mirrored,
            beautyEnabled: beautyEnabled,
            quality: quality,
            targetSize: targetPx
        )
        return result
    }

    /// 人像单轨口播全画幅渲染：无画中画白边，按目标比例居中铺满（兼容 16:9 与 3:4 竖版），支持背景虚化、自然磨皮与镜像。
    public static func renderFullFramePortrait(
        cameraImage: CGImage,
        mode: String,
        mirrored: Bool = false,
        beautyEnabled: Bool = false,
        quality: Quality,
        targetSize: CGSize,
        context: CIContext,
        cache: PortraitRenderCache? = nil
    ) -> CGImage? {
        guard targetSize.width > 4, targetSize.height > 4 else { return nil }
        let targetPx = CGSize(
            width: CGFloat(max(4, Int(targetSize.width.rounded()))),
            height: CGFloat(max(4, Int(targetSize.height.rounded())))
        )
        if let cached = cache?.cachedPortrait(
            for: cameraImage,
            isFullFrame: true,
            mode: mode,
            shape: "full_frame",
            mirrored: mirrored,
            beautyEnabled: beautyEnabled,
            quality: quality,
            targetSize: targetPx
        ) {
            return cached
        }
        guard let result = composePortrait(
            cameraImage: cameraImage,
            blurBackground: mode == "blur_background",
            mirrored: mirrored,
            beautyEnabled: beautyEnabled,
            quality: quality,
            targetPx: targetPx,
            context: context,
            cache: cache
        ) else {
            return nil
        }
        cache?.storePortrait(
            result,
            for: cameraImage,
            isFullFrame: true,
            mode: mode,
            shape: "full_frame",
            mirrored: mirrored,
            beautyEnabled: beautyEnabled,
            quality: quality,
            targetSize: targetPx
        )
        return result
    }

    private static func composePortrait(
        cameraImage: CGImage,
        blurBackground: Bool,
        mirrored: Bool,
        beautyEnabled: Bool,
        quality: Quality,
        targetPx: CGSize,
        context: CIContext,
        cache: PortraitRenderCache?
    ) -> CGImage? {
        let sourceCI = CIImage(cgImage: cameraImage)
        var prepared = aspectFillCrop(sourceCI, targetSize: targetPx)
        if mirrored {
            prepared = prepared
                .transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: targetPx.width, ty: 0))
                .cropped(to: CGRect(origin: .zero, size: targetPx))
        }
        if beautyEnabled {
            prepared = applyNaturalSkinSmoothing(to: prepared)
        }

        let composited: CIImage
        if blurBackground,
           let maskCI = generatePersonMask(from: prepared, quality: quality, targetExtent: prepared.extent, cache: cache) {
            let blurRadius = max(12.0, min(targetPx.width, targetPx.height) * 0.06)
            let blurred = prepared
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
                .cropped(to: prepared.extent)

            let blend = CIFilter(name: "CIBlendWithMask")
            blend?.setValue(prepared, forKey: kCIInputImageKey)
            blend?.setValue(blurred, forKey: kCIInputBackgroundImageKey)
            blend?.setValue(maskCI, forKey: kCIInputMaskImageKey)
            composited = blend?.outputImage?.cropped(to: prepared.extent) ?? prepared
        } else {
            composited = prepared
        }

        return context.createCGImage(composited, from: prepared.extent)
    }

    /// 轻量自然磨皮与提亮（纯肤质平滑 + 微量健康气色提亮，不做任何几何瘦脸变形）。
    private static func applyNaturalSkinSmoothing(to image: CIImage) -> CIImage {
        let smoothed = image
            .applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": 0.032,
                "inputSharpness": 0.35
            ])
            .applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: 0.025,
                kCIInputSaturationKey: 1.04,
                kCIInputContrastKey: 1.01
            ])
            .cropped(to: image.extent)
        return smoothed
    }

    private static func aspectFillCrop(_ image: CIImage, targetSize: CGSize) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }

        let scale = max(targetSize.width / extent.width, targetSize.height / extent.height)
        let shifted = image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let scaledW = extent.width * scale
        let scaledH = extent.height * scale
        let cropX = (scaledW - targetSize.width) * 0.5
        let cropY = (scaledH - targetSize.height) * 0.5
        return shifted
            .cropped(to: CGRect(x: cropX, y: cropY, width: targetSize.width, height: targetSize.height))
            .transformed(by: CGAffineTransform(translationX: -cropX, y: -cropY))
            .cropped(to: CGRect(origin: .zero, size: targetSize))
    }

    private static func generatePersonMask(
        from image: CIImage,
        quality: Quality,
        targetExtent: CGRect,
        cache: PortraitRenderCache?
    ) -> CIImage? {
        let request: VNGeneratePersonSegmentationRequest
        if let cache {
            request = cache.segmentationRequest(for: quality)
        } else {
            let created = VNGeneratePersonSegmentationRequest()
            created.qualityLevel = (quality == .exportAccurate) ? .accurate : .balanced
            created.outputPixelFormat = kCVPixelFormatType_OneComponent8
            request = created
        }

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

    private static func clipWithBorder(image: CGImage, size: CGSize, shape: String) -> CGImage? {
        let intW = max(4, Int(size.width.rounded()))
        let intH = max(4, Int(size.height.rounded()))
        guard let cg = CGContext(
            data: nil,
            width: intW,
            height: intH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let rect = CGRect(x: 0, y: 0, width: CGFloat(intW), height: CGFloat(intH))
        let minSide = min(rect.width, rect.height)
        let lineWidth = max(2.0, minSide * 0.022)
        let strokeRect = rect.insetBy(dx: lineWidth * 0.5, dy: lineWidth * 0.5)

        cg.saveGState()
        switch shape {
        case "rounded_rect":
            let radius = minSide * 0.14
            cg.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            cg.clip()
        case "rectangle":
            cg.clip(to: rect)
        default:
            cg.addEllipse(in: rect)
            cg.clip()
        }
        cg.draw(image, in: rect)
        cg.restoreGState()

        cg.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
        cg.setLineWidth(lineWidth)
        switch shape {
        case "rounded_rect":
            let insetRadius = max(2, minSide * 0.14 - lineWidth * 0.5)
            cg.addPath(CGPath(roundedRect: strokeRect, cornerWidth: insetRadius, cornerHeight: insetRadius, transform: nil))
            cg.strokePath()
        case "rectangle":
            cg.stroke(strokeRect)
        default:
            cg.strokeEllipse(in: strokeRect)
        }
        return cg.makeImage()
    }
}
