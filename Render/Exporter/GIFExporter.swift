import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreImage
import CoreGraphics
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// GIF 动图导出器（B5：轻量演示片段导出为可嵌入文档/README 的动图）。
public enum GIFExporter {

    public static func exportGIF(
        package: ProjectPackage,
        project: Project,
        timeline: Timeline,
        events: [MouseEvent],
        outputURL: URL,
        maxWidth: Int = 960,
        fps: Int = AppConstants.gifDefaultFps,
        onProgress: (@Sendable (Int64, Int64, Int64) -> Void)? = nil
    ) async throws -> Int {
        let keepSegments = timeline.segments.filter { $0.status == .keep && $0.range.isOrdered }
        let totalOutUs = timeline.timelineDurationUs
        guard !keepSegments.isEmpty, totalOutUs > 0 else {
            throw VideoExportError.emptyKeepTimeline
        }

        try ExportService.validateOutputURL(outputURL, package: package)
        let overlays = try ExportOverlayData.load(package: package, project: project, timeline: timeline)
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporaryURL = ExportFileTransaction.temporaryURL(for: outputURL)

        let aspect = CGFloat(project.canvas.height) / CGFloat(max(1, project.canvas.width))
        let width = min(maxWidth, project.canvas.width)
        let height = max(2, Int((CGFloat(width) * aspect).rounded()))
        let size = CGSize(width: width - (width % 2), height: height - (height % 2))

        let clock = FrameClock(fps: max(1, fps))
        // 精确计算与循环体一致的总帧数，避免 CGImageDestination 容量不匹配丢帧或封装失败。
        let exactTotalFrames = keepSegments.reduce(0) { sum, seg in
            sum + max(1, clock.frameCount(durationUs: seg.range.durationUs))
        }

        let hasScreenTrack = project.tracks.contains { $0.type == .macScreen || $0.type == .iosScreen }
        let hasCameraTrack = project.tracks.contains { $0.type == .camera }
        let isCameraOnly = !hasScreenTrack && hasCameraTrack
        let hasIOSTrack = project.tracks.contains { $0.type == .iosScreen }
        let needsMacCursor = !isCameraOnly && keepSegments.contains { seg in
            (seg.layout ?? .macWithPip) == .macWithPip || !hasIOSTrack
        }
        let needsIOSCursor = !isCameraOnly && keepSegments.contains { ($0.layout ?? .macWithPip) == .iosShowcase }
        let needsCameraCursor = isCameraOnly || (
            project.style.portraitMode != "off" && keepSegments.contains { ($0.layout ?? .macWithPip) == .macWithPip }
        )

        let screenCursor = try await makeCursor(for: .macScreen, package: package, project: project, createReader: needsMacCursor)
        let iosCursor = try await makeCursor(for: .iosScreen, package: package, project: project, createReader: needsIOSCursor)
        let cameraCursor = try await makeCursor(for: .camera, package: package, project: project, createReader: needsCameraCursor)
        let staticScreen = needsMacCursor ? MediaTrackImageLoader.loadStaticTrackImage(for: .macScreen, package: package, project: project) : nil
        let staticIOS = needsIOSCursor ? MediaTrackImageLoader.loadStaticTrackImage(for: .iosScreen, package: package, project: project) : nil
        let staticCamera = needsCameraCursor ? MediaTrackImageLoader.loadStaticTrackImage(for: .camera, package: package, project: project) : nil
        let customWallpaper = MediaTrackImageLoader.loadCustomWallpaper(for: project.style, in: package)

        guard let destination = CGImageDestinationCreateWithURL(
            temporaryURL as CFURL,
            UTType.gif.identifier as CFString,
            max(1, exactTotalFrames),
            nil
        ) else {
            let error = VideoExportError.cannotCreateWriter("无法创建 GIF 写入目标")
            try ExportFileTransaction.discard(temporaryURL: temporaryURL, because: error)
            throw error
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        let delaySeconds = 1.0 / Double(max(1, fps))
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delaySeconds]
        ]

        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        let backdropCache = FrameBackdropCache()
        let portraitCache = PortraitRenderCache()
        let cursorIndex = CursorSmoother.buildIndex(from: events)

        var frameCount = 0
        var timelineUs: Int64 = 0

        do {
            for segment in keepSegments {
                let segFrames = max(1, clock.frameCount(durationUs: segment.range.durationUs))
                for idx in 0..<segFrames {
                    if Task.isCancelled {
                        throw VideoExportError.cancelled
                    }
                    let localUs = clock.us(forFrame: idx)
                    let sourceUs = min(segment.sourceEndUs - 1, segment.sourceStartUs + localUs)
                    let outUs = timelineUs + localUs

                    let screenCG = try screenCursor?.image(atSourceUs: sourceUs, context: ciContext) ?? staticScreen
                    let iosCG = try iosCursor?.image(atSourceUs: sourceUs, context: ciContext) ?? staticIOS
                    let cameraCG = try cameraCursor?.image(atSourceUs: sourceUs, context: ciContext) ?? staticCamera
                    let activeSubtitle = overlays.subtitleCues.isEmpty
                        ? nil
                        : SubtitleGenerator.activeCue(atSourceUs: sourceUs, cues: overlays.subtitleCues)?.text

                    if let rendered = FrameCanvasRenderer.renderFrame(
                        sourceUs: sourceUs,
                        outputSize: size,
                        project: project,
                        timeline: timeline,
                        screenImage: screenCG,
                        iosImage: iosCG,
                        cameraImage: cameraCG,
                        wallpaperImage: customWallpaper,
                        events: events,
                        smoothedCursorSamples: cursorIndex.samples,
                        cursorIndex: cursorIndex,
                        portraitQuality: .preview,
                        context: ciContext,
                        backdropCache: backdropCache,
                        portraitCache: portraitCache,
                        redactions: overlays.redactions,
                        callouts: overlays.callouts,
                        subtitleText: activeSubtitle,
                        chapters: overlays.chapters
                    ) {
                        CGImageDestinationAddImage(destination, rendered, frameProperties as CFDictionary)
                        frameCount += 1
                        if frameCount == 1 || frameCount % 5 == 0 {
                            onProgress?(outUs, totalOutUs, 0)
                        }
                    }
                }
                timelineUs += segment.range.durationUs
            }

            guard CGImageDestinationFinalize(destination) else {
                throw VideoExportError.writerFailed("GIF 文件封装失败")
            }
        } catch {
            try ExportFileTransaction.discard(temporaryURL: temporaryURL, because: error)
            throw error
        }

        do {
            try ExportFileTransaction.commit(temporaryURL: temporaryURL, to: outputURL)
        } catch {
            try ExportFileTransaction.discard(temporaryURL: temporaryURL, because: error)
            throw error
        }
        onProgress?(totalOutUs, totalOutUs, 0)
        return frameCount
    }

    private static func makeCursor(
        for type: TrackType,
        package: ProjectPackage,
        project: Project,
        createReader: Bool
    ) async throws -> SequentialVideoFrameCursor? {
        guard let track = project.tracks.first(where: { $0.type == type }),
              MediaTrackImageLoader.isVideoTrack(track) else {
            return nil
        }
        let url = package.trackURL(track)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw VideoExportError.cannotCreateWriter("缺少声明的视频轨文件：\(track.file)")
        }
        guard createReader else { return nil }
        return try await SequentialVideoFrameCursor.create(url: url, startOffsetUs: track.startOffsetUs)
    }
}
