import Foundation
import AVFoundation
import CoreImage
import CoreVideo
import CoreMedia
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// `AVVideoCompositing` 指令对象，携带当前合成渲染所需的工程上下文。
public final class FocusCutCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    public let timeRange: CMTimeRange
    public let enablePostProcessing = true
    public let containsTweening = true
    public let sourceTrackIDs: [CMPersistentTrackID]
    public var requiredSourceTrackIDs: [NSValue]? {
        sourceTrackIDs.map { NSNumber(value: $0) }
    }
    public let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    public let project: Project
    public let timeline: Timeline
    public let events: [MouseEvent]
    public let smoothedCursorSamples: [CursorSample]
    public let cursorIndex: CursorSmoother.CursorEventIndex
    public let primaryScreenTrackID: CMPersistentTrackID
    public let iosScreenTrackID: CMPersistentTrackID?
    public let cameraTrackID: CMPersistentTrackID?

    public init(
        timeRange: CMTimeRange,
        requiredSourceTrackIDs: [CMPersistentTrackID],
        project: Project,
        timeline: Timeline,
        events: [MouseEvent],
        primaryScreenTrackID: CMPersistentTrackID,
        iosScreenTrackID: CMPersistentTrackID? = nil,
        cameraTrackID: CMPersistentTrackID? = nil
    ) {
        self.timeRange = timeRange
        self.sourceTrackIDs = requiredSourceTrackIDs
        self.project = project
        self.timeline = timeline
        self.events = events
        let index = CursorSmoother.buildIndex(from: events)
        self.smoothedCursorSamples = index.samples
        self.cursorIndex = index
        self.primaryScreenTrackID = primaryScreenTrackID
        self.iosScreenTrackID = iosScreenTrackID
        self.cameraTrackID = cameraTrackID
        super.init()
    }
}

/// 标准 `AVVideoCompositing` 合成器实现（spec.md §7.2）。
public final class FocusCutVideoCompositor: NSObject, AVVideoCompositing {

    private static let threadContextKey = "local.focuscut.compositor.ciContext"
    private static let threadBackdropKey = "local.focuscut.compositor.backdropCache"
    private static let threadPortraitKey = "local.focuscut.compositor.portraitCache"

    private static func threadLocalCIContext() -> CIContext {
        let dict = Thread.current.threadDictionary
        if let existing = dict[threadContextKey] as? CIContext {
            return existing
        }
        let created = CIContext(options: [.useSoftwareRenderer: false])
        dict[threadContextKey] = created
        return created
    }

    private static func threadLocalBackdropCache() -> FrameBackdropCache {
        let dict = Thread.current.threadDictionary
        if let existing = dict[threadBackdropKey] as? FrameBackdropCache {
            return existing
        }
        let created = FrameBackdropCache()
        dict[threadBackdropKey] = created
        return created
    }

    private static func threadLocalPortraitCache() -> PortraitRenderCache {
        let dict = Thread.current.threadDictionary
        if let existing = dict[threadPortraitKey] as? PortraitRenderCache {
            return existing
        }
        let created = PortraitRenderCache()
        dict[threadPortraitKey] = created
        return created
    }

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
    }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func startRequest(_ asyncVideoCompositionRequest: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = asyncVideoCompositionRequest.videoCompositionInstruction
            as? FocusCutCompositionInstruction else {
            asyncVideoCompositionRequest.finishCancelledRequest()
            return
        }

        let ciContext = Self.threadLocalCIContext()
        let backdropCache = Self.threadLocalBackdropCache()
        let portraitCache = Self.threadLocalPortraitCache()
        let compositionUs = Int64(
            CMTimeConvertScale(asyncVideoCompositionRequest.compositionTime, timescale: 1_000_000, method: .default).value
        )
        // D3：将时间线 compositionTime 映射回源媒体时间 sourceUs，避免 cut 段后布局/缩放/光标错位。
        let sourceUs = Self.sourceTimeUs(forCompositionUs: compositionUs, timeline: instruction.timeline)

        let screenBuffer = asyncVideoCompositionRequest.sourceFrame(byTrackID: instruction.primaryScreenTrackID)
        let iosBuffer = instruction.iosScreenTrackID.flatMap {
            asyncVideoCompositionRequest.sourceFrame(byTrackID: $0)
        }
        let cameraBuffer = instruction.cameraTrackID.flatMap {
            asyncVideoCompositionRequest.sourceFrame(byTrackID: $0)
        }

        let screenCG = screenBuffer.flatMap { Self.makeCGImage(from: $0, context: ciContext) }
        let iosCG = iosBuffer.flatMap { Self.makeCGImage(from: $0, context: ciContext) }
        let cameraCG = cameraBuffer.flatMap { Self.makeCGImage(from: $0, context: ciContext) }

        guard let outputBuffer = asyncVideoCompositionRequest.renderContext.newPixelBuffer() else {
            asyncVideoCompositionRequest.finish(with: VideoExportError.pixelBufferCreationFailed)
            return
        }
        // 使用 outputBuffer 实际缩放后尺寸，兼容 renderContext.renderScale != 1.0。
        let pixelSize = CGSize(
            width: CVPixelBufferGetWidth(outputBuffer),
            height: CVPixelBufferGetHeight(outputBuffer)
        )

        let ok = FrameCanvasRenderer.render(
            into: outputBuffer,
            sourceUs: sourceUs,
            outputSize: pixelSize,
            project: instruction.project,
            timeline: instruction.timeline,
            screenImage: screenCG,
            iosImage: iosCG,
            cameraImage: cameraCG,
            events: instruction.events,
            smoothedCursorSamples: instruction.smoothedCursorSamples,
            cursorIndex: instruction.cursorIndex,
            portraitQuality: .preview,
            context: ciContext,
            backdropCache: backdropCache,
            portraitCache: portraitCache
        )
        if ok {
            asyncVideoCompositionRequest.finish(withComposedVideoFrame: outputBuffer)
        } else {
            asyncVideoCompositionRequest.finish(with: VideoExportError.pixelBufferCreationFailed)
        }
    }

    /// 将时间线时间（compositionTime，微秒）映射回对应的源媒体时间（D3）。
    public static func sourceTimeUs(forCompositionUs compositionUs: Int64, timeline: Timeline) -> Int64 {
        let clamped = max(0, compositionUs)
        var remaining = clamped
        var lastKeep: Segment?

        for segment in timeline.segments where segment.status == .keep && segment.range.isOrdered {
            lastKeep = segment
            let dur = segment.range.durationUs
            if remaining < dur {
                return segment.sourceStartUs + remaining
            }
            remaining -= dur
        }
        if let last = lastKeep {
            return max(last.sourceStartUs, last.sourceEndUs - 1)
        }
        return clamped
    }

    public static func makeCGImage(from pixelBuffer: CVPixelBuffer, context: CIContext) -> CGImage? {
        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        return context.createCGImage(ci, from: ci.extent)
    }

    public static func copy(_ image: CGImage, into pixelBuffer: CVPixelBuffer, context: CIContext) {
        let ci = CIImage(cgImage: image)
        context.render(ci, to: pixelBuffer)
    }
}
