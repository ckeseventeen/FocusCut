import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 多模态审片取证渲染器：合成帧导出 + 打码后 Vision OCR + 1600px 音画长图 + 接缝音频预览。
public enum FrameAuditRenderer {

    private static let maxStoryboardSpanUs: Int64 = 40_000_000

    public static func exportFrame(
        package: ProjectPackage,
        sourceUs: Int64,
        disableZoom: Bool,
        runOCR: Bool,
        outputURL: URL
    ) async throws -> FrameAuditResult {
        try ExportService.validateOutputURL(outputURL, package: package)
        let project = try package.loadProject()
        let timeline = try loadTimelineOrDefault(package: package, project: project)
        let events = FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path)
            ? try package.loadMouseEvents()
            : []
        let redactions = try package.loadRedactions()
        let callouts = try package.loadCallouts()
        let needsTranscript = project.style.subtitlesBurnEnabled || project.style.chapterBarEnabled
        let loadedTranscript: Transcript? = (needsTranscript && FileManager.default.fileExists(atPath: package.transcriptJSON.path))
            ? try package.loadTranscript()
            : nil
        let subtitleText: String? = project.style.subtitlesBurnEnabled
            ? loadedTranscript.flatMap {
                SubtitleGenerator.activeCue(
                    atSourceUs: sourceUs,
                    cues: SubtitleGenerator.generate(transcript: $0, timeline: timeline).cues
                )?.text
            }
            : nil
        let chapters: [VideoChapter] = project.style.chapterBarEnabled
            ? ChapterGenerator.generate(
                timeline: timeline,
                transcript: loadedTranscript,
                script: try package.loadScript(),
                telemetry: try package.loadPrompterTelemetry()
            )
            : []

        let size = auditFrameSize(for: project, runOCR: runOCR)
        let screenCG = await extractTrackFrame(package: package, project: project, type: .macScreen, sourceUs: sourceUs, maxSize: size)
        let iosCG = await extractTrackFrame(package: package, project: project, type: .iosScreen, sourceUs: sourceUs, maxSize: size)
        let camCG = await extractTrackFrame(package: package, project: project, type: .camera, sourceUs: sourceUs, maxSize: size)
        let wallpaperCG = MediaTrackImageLoader.loadCustomWallpaper(for: project.style, in: package)
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])

        guard let rendered = FrameCanvasRenderer.renderFrame(
            sourceUs: sourceUs,
            outputSize: size,
            project: project,
            timeline: timeline,
            screenImage: screenCG,
            iosImage: iosCG,
            cameraImage: camCG,
            wallpaperImage: wallpaperCG,
            events: events,
            portraitQuality: .preview,
            context: ciContext,
            redactions: redactions,
            callouts: callouts,
            subtitleText: subtitleText,
            chapters: chapters,
            disableZoom: disableZoom
        ) else {
            throw VideoExportError.pixelBufferCreationFailed
        }

        try writePNG(rendered, to: outputURL, package: package)
        let boxes = runOCR ? try recognizeText(in: rendered) : nil
        return FrameAuditResult(
            path: outputURL.path,
            sourceUs: sourceUs,
            width: rendered.width,
            height: rendered.height,
            zoomDisabled: disableZoom,
            text: boxes
        )
    }

    public static func exportStoryboard(
        package: ProjectPackage,
        fromUs: Int64,
        toUs: Int64,
        everyUs: Int64,
        outputURL: URL
    ) async throws -> StoryboardAuditResult {
        try ExportService.validateOutputURL(outputURL, package: package)
        let project = try package.loadProject()
        let timeline = try loadTimelineOrDefault(package: package, project: project)
        let startUs = max(0, min(fromUs, max(0, project.sourceDurationUs - 1)))
        let rawEnd = toUs > startUs ? toUs : min(project.sourceDurationUs, startUs + 20_000_000)
        let endUs = min(project.sourceDurationUs, min(startUs + maxStoryboardSpanUs, rawEnd))
        let spanUs = max(1_000, endUs - startUs)
        let stepUs = max(1_000_000, everyUs > 0 ? everyUs : spanUs / 6)

        var sampleTimes: [Int64] = []
        var t = startUs
        while t < endUs && sampleTimes.count < 8 {
            sampleTimes.append(t)
            t += stepUs
        }
        if sampleTimes.isEmpty { sampleTimes = [startUs] }

        let canvasW = 1600
        let canvasH = 420
        let padX: CGFloat = 24
        let trackW = CGFloat(canvasW) - padX * 2

        let thumbCount = sampleTimes.count
        let thumbGap: CGFloat = 8
        let thumbW = (trackW - thumbGap * CGFloat(max(0, thumbCount - 1))) / CGFloat(thumbCount)
        let thumbH: CGFloat = 136
        let events = FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path)
            ? try package.loadMouseEvents()
            : []
        let redactions = try package.loadRedactions()
        let callouts = try package.loadCallouts()

        var screenFrames: [CGImage?] = []
        screenFrames.reserveCapacity(sampleTimes.count)
        for sampleUs in sampleTimes {
            screenFrames.append(await extractTrackFrame(package: package, project: project, type: .macScreen, sourceUs: sampleUs, maxSize: CGSize(width: 1280, height: 720)))
        }
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])

        guard let cg = CGContext(
            data: nil,
            width: canvasW,
            height: canvasH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw VideoExportError.pixelBufferCreationFailed
        }

        cg.translateBy(x: 0, y: CGFloat(canvasH))
        cg.scaleBy(x: 1, y: -1)
        cg.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

        for (idx, sampleUs) in sampleTimes.enumerated() {
            let x = padX + CGFloat(idx) * (thumbW + thumbGap)
            let rect = CGRect(x: x, y: 20, width: thumbW, height: thumbH)
            if let rendered = FrameCanvasRenderer.renderFrame(
                sourceUs: sampleUs,
                outputSize: CGSize(width: 320, height: 180),
                project: project,
                timeline: timeline,
                screenImage: screenFrames[idx],
                events: events,
                context: ciContext,
                redactions: redactions,
                callouts: callouts
            ) {
                FrameCanvasPrimitives.drawCGImageFlipped(rendered, in: rect, cg: cg)
            }
            drawLabel(String(format: "%.1fs", Double(sampleUs) / 1_000_000.0), at: CGPoint(x: x + 4, y: 26), size: 11, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.9), cg: cg)
        }

        // Lane 2: 10ms RMS 波形
        let waveRect = CGRect(x: padX, y: 174, width: trackW, height: 92)
        cg.setFillColor(CGColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1))
        cg.fill(waveRect)
        if let mic = project.tracks.first(where: { $0.type == .microphone }),
           mic.file.lowercased().hasSuffix(".wav"),
           FileManager.default.fileExists(atPath: package.trackURL(mic).path),
           let wave = try? package.loadWave(for: mic) {
            drawWaveform(wave: wave, fromUs: startUs - mic.startOffsetUs, toUs: endUs - mic.startOffsetUs, in: waveRect, cg: cg)
        }

        // Lane 3: 逐词块 + 剪除斜纹区
        let wordRect = CGRect(x: padX, y: 280, width: trackW, height: 64)
        cg.setFillColor(CGColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1))
        cg.fill(wordRect)
        if let transcript = try? package.loadTranscript() {
            for word in transcript.words where word.endUs > startUs && word.startUs < endUs {
                let x1 = padX + CGFloat(max(startUs, word.startUs) - startUs) / CGFloat(spanUs) * trackW
                let x2 = padX + CGFloat(min(endUs, word.endUs) - startUs) / CGFloat(spanUs) * trackW
                let w = max(2, x2 - x1)
                cg.setFillColor(CGColor(red: 0.24, green: 0.45, blue: 0.85, alpha: 0.45))
                cg.fill(CGRect(x: x1, y: wordRect.minY + 14, width: w, height: 34))
                if w >= 20 {
                    drawLabel(String(word.text.prefix(4)), at: CGPoint(x: x1 + 2, y: wordRect.minY + 24), size: 11, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.92), cg: cg)
                }
            }
        }
        for seg in timeline.segments where seg.status == .cut && seg.sourceEndUs > startUs && seg.sourceStartUs < endUs {
            let x1 = padX + CGFloat(max(startUs, seg.sourceStartUs) - startUs) / CGFloat(spanUs) * trackW
            let x2 = padX + CGFloat(min(endUs, seg.sourceEndUs) - startUs) / CGFloat(spanUs) * trackW
            cg.setFillColor(CGColor(red: 0.92, green: 0.26, blue: 0.25, alpha: 0.30))
            cg.fill(CGRect(x: x1, y: waveRect.minY, width: max(2, x2 - x1), height: wordRect.maxY - waveRect.minY))
        }

        // Lane 4: 点击与按键事件标记 + 时间轴刻度
        let actY: CGFloat = 368
        for event in events where event.tUs >= startUs && event.tUs <= endUs {
            let ex = padX + CGFloat(event.tUs - startUs) / CGFloat(spanUs) * trackW
            switch event.type {
            case .leftDown:
                cg.setFillColor(CGColor(red: 0.25, green: 0.65, blue: 1.0, alpha: 1))
                cg.fillEllipse(in: CGRect(x: ex - 4, y: actY - 4, width: 8, height: 8))
            case .keyDown:
                cg.setFillColor(CGColor(red: 1.0, green: 0.72, blue: 0.2, alpha: 1))
                cg.fill(CGRect(x: ex - 2, y: actY - 7, width: 4, height: 14))
            case .zoomBookmark:
                cg.setFillColor(CGColor(red: 0.75, green: 0.45, blue: 1.0, alpha: 1))
                cg.fill(CGRect(x: ex - 4, y: actY - 4, width: 8, height: 8))
            default:
                continue
            }
        }
        drawLabel(
            String(format: "源时间 %.1fs — %.1fs（红区=已剪，蓝点=点击，黄条=按键）", Double(startUs) / 1_000_000.0, Double(endUs) / 1_000_000.0),
            at: CGPoint(x: padX, y: 392),
            size: 12,
            color: CGColor(red: 0.82, green: 0.84, blue: 0.88, alpha: 0.9),
            cg: cg
        )

        guard let image = cg.makeImage() else {
            throw VideoExportError.pixelBufferCreationFailed
        }
        try writePNG(image, to: outputURL, package: package)
        return StoryboardAuditResult(path: outputURL.path, fromUs: startUs, toUs: endUs, frameCount: sampleTimes.count, width: canvasW, height: canvasH)
    }

    public static func exportCutPreviewWAV(
        package: ProjectPackage,
        cutIndex: Int,
        windowUs: Int64 = 2_000_000,
        outputURL: URL
    ) throws -> String {
        try ExportService.validateOutputURL(outputURL, package: package)
        let project = try package.loadProject()
        let timeline = try loadTimelineOrDefault(package: package, project: project)
        guard let mic = project.tracks.first(where: { $0.type == .microphone }),
              mic.file.lowercased().hasSuffix(".wav") else {
            throw VideoExportError.audioDecodingFailed("工程缺少 WAV 麦克风轨道")
        }
        let cutSegments = timeline.segments.filter { $0.status == .cut && $0.range.isOrdered }
        guard cutSegments.indices.contains(cutIndex) else {
            throw VideoExportError.audioDecodingFailed("切点索引越界：\(cutIndex)（共有 \(cutSegments.count) 个切点）")
        }
        let targetCut = cutSegments[cutIndex]
        let wave = try package.loadWave(for: mic)
        let rendered = AudioCrossfadeRenderer.render(
            timeline: timeline,
            sources: [.init(wave: wave, startOffsetUs: mic.startOffsetUs, gain: 1.0)]
        )
        let spliceOutUs = timeline.segments
            .filter { $0.status == .keep && $0.sourceEndUs <= targetCut.sourceStartUs }
            .reduce(Int64(0)) { $0 + $1.range.durationUs }
        let startOutUs = max(0, min(rendered.durationUs, spliceOutUs - windowUs))
        let endOutUs = max(startOutUs, min(rendered.durationUs, spliceOutUs + windowUs))
        let startFrame = max(0, min(rendered.frameCount, Int((startOutUs * Int64(rendered.sampleRate)) / 1_000_000)))
        let endFrame = max(startFrame, min(rendered.frameCount, Int((endOutUs * Int64(rendered.sampleRate)) / 1_000_000)))
        let ch = rendered.channels
        let lower = max(0, min(rendered.samples.count, startFrame * ch))
        let upper = max(lower, min(rendered.samples.count, endFrame * ch))
        let slice = Array(rendered.samples[lower..<upper])
        let snippet = PCMWaveFile(sampleRate: rendered.sampleRate, channels: ch, bitsPerSample: rendered.bitsPerSample, samples: slice)
        try package.writeAtomically(snippet.encoded(), to: outputURL)
        return outputURL.path
    }

    // MARK: - 辅助

    private static func loadTimelineOrDefault(package: ProjectPackage, project: Project) throws -> Timeline {
        if FileManager.default.fileExists(atPath: package.timelineJSON.path) {
            return try JSONDecoder().decode(Timeline.self, from: package.loadTimelineData())
        }
        return Timeline(segments: [Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: project.sourceDurationUs, status: .keep, layout: .macWithPip)])
    }

    private static func auditFrameSize(for project: Project, runOCR: Bool) -> CGSize {
        let baseW = CGFloat(max(1, project.canvas.width))
        let baseH = CGFloat(max(1, project.canvas.height))
        let maxW: CGFloat = runOCR ? 2560 : 1280
        let maxH: CGFloat = runOCR ? 1440 : 720
        let scale = min(1.0, min(maxW / baseW, maxH / baseH))
        let width = max(2, Int((baseW * scale).rounded()) & ~1)
        let height = max(2, Int((baseH * scale).rounded()) & ~1)
        return CGSize(width: width, height: height)
    }

    private static func extractTrackFrame(
        package: ProjectPackage,
        project: Project,
        type: TrackType,
        sourceUs: Int64,
        maxSize: CGSize
    ) async -> CGImage? {
        guard let track = project.tracks.first(where: { $0.type == type }) else { return nil }
        if MediaTrackImageLoader.isImageTrack(track) {
            return MediaTrackImageLoader.loadCGImage(relativePath: track.file, in: package)
        }
        guard MediaTrackImageLoader.isVideoTrack(track) else { return nil }
        let url = package.trackURL(track)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        if type == .camera && sourceUs < track.startOffsetUs {
            return nil
        }
        let mediaUs = max(0, sourceUs - track.startOffsetUs)
        if type == .camera && mediaUs < 2_000_000 {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        let time = CMTime(value: mediaUs, timescale: 1_000_000)
        return (try? await generator.image(at: time))?.image
    }
}
