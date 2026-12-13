import Foundation
import CoreGraphics
import CoreImage
import CoreVideo

/// 采集回调串行队列上的轻量节流缩略图生成器。
///
/// 仅在采集源自有的串行 `DispatchQueue` 内使用（非 `Sendable`），避免锁开销与并发逃生口。
public final class PreviewFrameDownscaler {

    private let minIntervalUs: Int64
    private let maxWidth: Int
    private let ciContext: CIContext
    private var lastEmitHostUs: Int64 = 0

    public init(minIntervalUs: Int64, maxWidth: Int) {
        self.minIntervalUs = max(16_000, minIntervalUs)
        self.maxWidth = max(64, maxWidth)
        self.ciContext = CIContext(options: [.useSoftwareRenderer: false])
    }

    public func makeImage(from pixelBuffer: CVPixelBuffer, force: Bool = false) -> CGImage? {
        let nowUs = CaptureClock.hostNowUs()
        if !force && lastEmitHostUs > 0 && (nowUs - lastEmitHostUs) < minIntervalUs {
            return nil
        }
        guard let image = Self.downscale(pixelBuffer, maxWidth: maxWidth, context: ciContext) else {
            return nil
        }
        lastEmitHostUs = nowUs
        return image
    }

    /// 把像素缓冲等比缩放到 `maxWidth` 以内并产出偶数像素宽高的 `CGImage`（供测试与实时预览共享）。
    public static func downscale(
        _ pixelBuffer: CVPixelBuffer,
        maxWidth: Int,
        context: CIContext
    ) -> CGImage? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        let targetWidth = min(width, max(64, maxWidth))
        let scale = Double(targetWidth) / Double(width)
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let outputCI: CIImage
        let renderExtent: CGRect
        if scale < 0.999 {
            let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let outW = max(2, Int((Double(width) * scale).rounded()))
            let outH = max(2, Int((Double(height) * scale).rounded()))
            renderExtent = CGRect(x: 0, y: 0, width: outW, height: outH)
            outputCI = scaled.cropped(to: renderExtent)
        } else {
            renderExtent = CGRect(x: 0, y: 0, width: width, height: height)
            outputCI = ciImage
        }
        return context.createCGImage(outputCI, from: renderExtent)
    }
}
