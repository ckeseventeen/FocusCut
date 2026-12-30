import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import Vision
#if canImport(FocusCutCore)
import FocusCutCore
#endif

extension FrameAuditRenderer {

    static func recognizeText(in image: CGImage) throws -> [OCRTextBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.0
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let box = obs.boundingBox
            return OCRTextBox(
                text: top.string,
                x: Double(box.origin.x),
                y: Double(1.0 - box.origin.y - box.size.height),
                width: Double(box.size.width),
                height: Double(box.size.height),
                confidence: top.confidence
            )
        }
    }

    static func drawWaveform(wave: PCMWaveFile, fromUs: Int64, toUs: Int64, in rect: CGRect, cg: CGContext) {
        let bars = 160
        let spanUs = max(1, toUs - fromUs)
        let barW = rect.width / CGFloat(bars)
        let fullScale = Double(max(1, wave.fullScale))
        cg.setFillColor(CGColor(red: 0.32, green: 0.72, blue: 0.96, alpha: 0.85))
        for i in 0..<bars {
            let sUs = fromUs + (spanUs * Int64(i)) / Int64(bars)
            let eUs = fromUs + (spanUs * Int64(i + 1)) / Int64(bars)
            let sIdx = max(0, min(wave.frameCount, Int((sUs * Int64(wave.sampleRate)) / 1_000_000)))
            let eIdx = max(sIdx, min(wave.frameCount, Int((eUs * Int64(wave.sampleRate)) / 1_000_000)))
            var peak: Double = 0
            if eIdx > sIdx {
                let stride = max(1, (eIdx - sIdx) / 24)
                var idx = sIdx
                while idx < eIdx {
                    let sampleIndex = idx * wave.channels
                    if sampleIndex < wave.samples.count {
                        let v = abs(Double(wave.samples[sampleIndex])) / fullScale
                        if v > peak { peak = v }
                    }
                    idx += stride
                }
            }
            let h = max(2, rect.height * 0.84 * CGFloat(min(1, peak * 1.4)))
            cg.fill(CGRect(x: rect.minX + CGFloat(i) * barW, y: rect.midY - h * 0.5, width: max(1, barW - 1), height: h))
        }
    }

    static func drawLabel(_ text: String, at point: CGPoint, size: CGFloat, color: CGColor, cg: CGContext) {
        let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, size, nil)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        cg.saveGState()
        cg.translateBy(x: point.x, y: point.y + bounds.height + bounds.minY)
        cg.scaleBy(x: 1, y: -1)
        cg.textPosition = .zero
        CTLineDraw(line, cg)
        cg.restoreGState()
    }

    static func writePNG(_ image: CGImage, to url: URL, package: ProjectPackage) throws {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw VideoExportError.cannotCreateWriter("无法创建 PNG 编码器")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw VideoExportError.cannotCreateWriter("PNG 写入失败")
        }
        try package.writeAtomically(data as Data, to: url)
    }
}
