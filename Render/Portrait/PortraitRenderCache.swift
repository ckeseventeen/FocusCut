import Foundation
import CoreGraphics
import Vision
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 非 `Sendable` 人像渲染缓存（与 `FrameBackdropCache` 隔离策略一致）：
/// 复用 Vision 分割请求、单槽同源人像帧结果与有界阴影精灵，消除重复推理与逐帧高斯阴影卷积。
public final class PortraitRenderCache {

    public struct ShadowSprite {
        public let image: CGImage
        public let pad: CGFloat
    }

    private struct PortraitKey: Equatable {
        let isFullFrame: Bool
        let mode: String
        let shape: String
        let mirrored: Bool
        let beautyEnabled: Bool
        let quality: PortraitSegmenter.Quality
        let width: Int
        let height: Int
    }

    private struct ShadowKey: Equatable {
        let shape: String
        let width: Int
        let height: Int
        let offsetTenths: Int
        let blurTenths: Int
    }

    private static let maxShadowSprites = 8

    private var accurateRequest: VNGeneratePersonSegmentationRequest?
    private var balancedRequest: VNGeneratePersonSegmentationRequest?

    private var lastSourceImage: CGImage?
    private var lastPortraitKey: PortraitKey?
    private var lastPortraitImage: CGImage?

    private var shadowSprites: [ShadowKey: ShadowSprite] = [:]
    private var shadowOrder: [ShadowKey] = []

    public private(set) var cacheHits: Int = 0
    public private(set) var cacheMisses: Int = 0
    public private(set) var shadowCacheHits: Int = 0

    public init() {}

    public func reset() {
        lastSourceImage = nil
        lastPortraitKey = nil
        lastPortraitImage = nil
        shadowSprites.removeAll()
        shadowOrder.removeAll()
        cacheHits = 0
        cacheMisses = 0
        shadowCacheHits = 0
    }

    func segmentationRequest(for quality: PortraitSegmenter.Quality) -> VNGeneratePersonSegmentationRequest {
        switch quality {
        case .exportAccurate:
            if let existing = accurateRequest { return existing }
            let created = VNGeneratePersonSegmentationRequest()
            created.qualityLevel = .accurate
            created.outputPixelFormat = kCVPixelFormatType_OneComponent8
            accurateRequest = created
            return created
        case .preview:
            if let existing = balancedRequest { return existing }
            let created = VNGeneratePersonSegmentationRequest()
            created.qualityLevel = .balanced
            created.outputPixelFormat = kCVPixelFormatType_OneComponent8
            balancedRequest = created
            return created
        }
    }

    func cachedPortrait(
        for sourceImage: CGImage,
        isFullFrame: Bool,
        mode: String,
        shape: String,
        mirrored: Bool,
        beautyEnabled: Bool,
        quality: PortraitSegmenter.Quality,
        targetSize: CGSize
    ) -> CGImage? {
        let key = makePortraitKey(
            isFullFrame: isFullFrame,
            mode: mode,
            shape: shape,
            mirrored: mirrored,
            beautyEnabled: beautyEnabled,
            quality: quality,
            targetSize: targetSize
        )
        // 使用对象指针恒等性（===）防止释放后地址复用造成的 ABA 串帧。
        if let lastSource = lastSourceImage,
           lastSource === sourceImage,
           lastPortraitKey == key,
           let cached = lastPortraitImage {
            cacheHits += 1
            return cached
        }
        cacheMisses += 1
        return nil
    }

    func storePortrait(
        _ portrait: CGImage,
        for sourceImage: CGImage,
        isFullFrame: Bool,
        mode: String,
        shape: String,
        mirrored: Bool,
        beautyEnabled: Bool,
        quality: PortraitSegmenter.Quality,
        targetSize: CGSize
    ) {
        lastSourceImage = sourceImage
        lastPortraitKey = makePortraitKey(
            isFullFrame: isFullFrame,
            mode: mode,
            shape: shape,
            mirrored: mirrored,
            beautyEnabled: beautyEnabled,
            quality: quality,
            targetSize: targetSize
        )
        lastPortraitImage = portrait
    }

    func shadowSprite(shape: String, size: CGSize, offsetY: CGFloat, blur: CGFloat) -> ShadowSprite? {
        let w = max(4, Int(size.width.rounded()))
        let h = max(4, Int(size.height.rounded()))
        let key = ShadowKey(
            shape: shape,
            width: w,
            height: h,
            offsetTenths: Int((offsetY * 10).rounded()),
            blurTenths: Int((blur * 10).rounded())
        )
        if let cached = shadowSprites[key] {
            shadowCacheHits += 1
            shadowOrder.removeAll { $0 == key }
            shadowOrder.append(key)
            return cached
        }

        let padInt = max(4, Int((blur * 1.6 + abs(offsetY) + 2).rounded(.up)))
        let totalW = w + padInt * 2
        let totalH = h + padInt * 2
        guard let cg = CGContext(
            data: nil,
            width: totalW,
            height: totalH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        cg.translateBy(x: 0, y: CGFloat(totalH))
        cg.scaleBy(x: 1, y: -1)
        cg.setShadow(
            offset: CGSize(width: 0, height: -offsetY),
            blur: blur,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
        )
        cg.setFillColor(CGColor(red: 0.12, green: 0.12, blue: 0.13, alpha: 1))
        let shapeRect = CGRect(x: CGFloat(padInt), y: CGFloat(padInt), width: CGFloat(w), height: CGFloat(h))
        switch shape {
        case "rounded_rect":
            let radius = min(shapeRect.width, shapeRect.height) * 0.14
            cg.addPath(CGPath(roundedRect: shapeRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            cg.fillPath()
        case "rectangle":
            cg.fill(shapeRect)
        default:
            cg.fillEllipse(in: shapeRect)
        }
        guard let image = cg.makeImage() else { return nil }

        if shadowSprites.count >= Self.maxShadowSprites, let oldest = shadowOrder.first {
            shadowOrder.removeFirst()
            shadowSprites.removeValue(forKey: oldest)
        }
        let sprite = ShadowSprite(image: image, pad: CGFloat(padInt))
        shadowSprites[key] = sprite
        shadowOrder.append(key)
        return sprite
    }

    private func makePortraitKey(
        isFullFrame: Bool,
        mode: String,
        shape: String,
        mirrored: Bool,
        beautyEnabled: Bool,
        quality: PortraitSegmenter.Quality,
        targetSize: CGSize
    ) -> PortraitKey {
        PortraitKey(
            isFullFrame: isFullFrame,
            mode: mode,
            shape: shape,
            mirrored: mirrored,
            beautyEnabled: beautyEnabled,
            quality: quality,
            width: max(4, Int(targetSize.width.rounded())),
            height: max(4, Int(targetSize.height.rounded()))
        )
    }
}
