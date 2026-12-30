import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import os

/// 预览帧渲染输入快照（纯 `Sendable` 值，供后台渲染 actor 消费，彻底离开 `@MainActor`）。
struct PreviewRenderRequest: Sendable {
    let package: ProjectPackage
    let project: Project
    let timeline: Timeline
    let sourceUs: Int64
    let events: [MouseEvent]
    let smoothedCursorSamples: [CursorSample]
    let outputSize: CGSize
    let transcript: Transcript

    init(
        package: ProjectPackage,
        project: Project,
        timeline: Timeline,
        sourceUs: Int64,
        events: [MouseEvent],
        smoothedCursorSamples: [CursorSample],
        outputSize: CGSize,
        transcript: Transcript = Transcript(language: "zh", model: "", words: [])
    ) {
        self.package = package
        self.project = project
        self.timeline = timeline
        self.sourceUs = sourceUs
        self.events = events
        self.smoothedCursorSamples = smoothedCursorSamples
        self.outputSize = outputSize
        self.transcript = transcript
    }
}

/// 后台预览渲染工作线程（复用 `AVAssetImageGenerator`、`CIContext`、`FrameBackdropCache`、打码配置与字幕表，避免阻塞主线程）。
actor PreviewRenderWorker {

    private static let logger = Logger(subsystem: "local.focuscut.app", category: "PreviewRenderWorker")

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let backdropCache = FrameBackdropCache()
    private var cachedRootPath: String?
    private var assets: [String: AVURLAsset] = [:]
    private var generators: [String: AVAssetImageGenerator] = [:]
    private var staticImages: [String: CGImage] = [:]
    private var cachedRedactionsStamp: (mtime: Date?, size: Int64?)?
    private var cachedRedactions: [RedactionRegion] = []
    private var cachedCalloutsStamp: (mtime: Date?, size: Int64?)?
    private var cachedCallouts: [CalloutAnnotation] = []
    private var cachedSubtitleTranscript: Transcript?
    private var cachedSubtitleTimeline: Timeline?
    private var cachedSubtitleCues: [SubtitleCue] = []
    private var cachedChapterTranscript: Transcript?
    private var cachedChapterTimeline: Timeline?
    private var cachedChapters: [VideoChapter] = []

    func resetCache() {
        cachedRootPath = nil
        assets.removeAll()
        generators.removeAll()
        staticImages.removeAll()
        cachedRedactionsStamp = nil
        cachedRedactions = []
        cachedCalloutsStamp = nil
        cachedCallouts = []
        cachedSubtitleTranscript = nil
        cachedSubtitleTimeline = nil
        cachedSubtitleCues = []
        cachedChapterTranscript = nil
        cachedChapterTimeline = nil
        cachedChapters = []
    }

    func render(_ request: PreviewRenderRequest) async -> CGImage? {
        if cachedRootPath != request.package.root.path {
            resetCache()
            cachedRootPath = request.package.root.path
        }

        let screenCG = await extractVisualFrame(
            package: request.package,
            project: request.project,
            type: .macScreen,
            sourceUs: request.sourceUs
        )
        let iosCG = await extractVisualFrame(
            package: request.package,
            project: request.project,
            type: .iosScreen,
            sourceUs: request.sourceUs
        )
        let camCG = await extractVisualFrame(
            package: request.package,
            project: request.project,
            type: .camera,
            sourceUs: request.sourceUs
        )
        let wallpaperCG = loadCustomWallpaper(for: request.project.style, in: request.package)
        let redactions = loadCachedRedactions(in: request.package)
        let callouts = loadCachedCallouts(in: request.package)
        let subtitleText: String? = request.project.style.subtitlesBurnEnabled
            ? SubtitleGenerator.activeCue(
                atSourceUs: request.sourceUs,
                cues: loadCachedSubtitleCues(transcript: request.transcript, timeline: request.timeline)
            )?.text
            : nil
        let chapters: [VideoChapter] = request.project.style.chapterBarEnabled
            ? loadCachedChapters(
                package: request.package,
                timeline: request.timeline,
                transcript: request.transcript
            )
            : []

        return FrameCanvasRenderer.renderFrame(
            sourceUs: request.sourceUs,
            outputSize: request.outputSize,
            project: request.project,
            timeline: request.timeline,
            screenImage: screenCG,
            iosImage: iosCG,
            cameraImage: camCG,
            wallpaperImage: wallpaperCG,
            events: request.events,
            smoothedCursorSamples: request.smoothedCursorSamples,
            portraitQuality: .preview,
            context: ciContext,
            backdropCache: backdropCache,
            redactions: redactions,
            callouts: callouts,
            subtitleText: subtitleText,
            chapters: chapters
        )
    }

    private func extractVisualFrame(
        package: ProjectPackage,
        project: Project,
        type: TrackType,
        sourceUs: Int64
    ) async -> CGImage? {
        guard let track = project.tracks.first(where: { $0.type == type }) else {
            return nil
        }

        if MediaTrackImageLoader.isImageTrack(track) {
            return cachedStaticImage(relativePath: track.file, in: package)
        }

        guard MediaTrackImageLoader.isVideoTrack(track) else {
            return nil
        }

        let url = package.trackURL(track)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        let generator: AVAssetImageGenerator
        if let existing = generators[url.path] {
            generator = existing
        } else {
            let asset: AVURLAsset
            if let cachedAsset = assets[url.path] {
                asset = cachedAsset
            } else {
                let createdAsset = AVURLAsset(url: url)
                assets[url.path] = createdAsset
                asset = createdAsset
            }
            let created = AVAssetImageGenerator(asset: asset)
            created.appliesPreferredTrackTransform = true
            created.maximumSize = CGSize(width: 1280, height: 720)
            generators[url.path] = created
            generator = created
        }

        if type == .camera && sourceUs < track.startOffsetUs {
            return nil
        }
        let mediaUs = max(0, sourceUs - track.startOffsetUs)
        let tolerance = (type == .camera && mediaUs < 2_000_000)
            ? CMTime.zero
            : CMTime(value: 100_000, timescale: 1_000_000)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let time = CMTime(value: mediaUs, timescale: 1_000_000)
        return await withCheckedContinuation { continuation in
            let completion = Self.makeImageCompletion(continuation)
            generator.generateCGImageAsynchronously(for: time, completionHandler: completion)
        }
    }

    private func fileStamp(at url: URL) -> (mtime: Date?, size: Int64?)? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return (nil, nil) }
        do {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            return (
                attrs[.modificationDate] as? Date,
                (attrs[.size] as? NSNumber)?.int64Value
            )
        } catch {
            Self.logger.error("读取 \(url.lastPathComponent, privacy: .public) 属性失败：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func loadCachedRedactions(in package: ProjectPackage) -> [RedactionRegion] {
        guard let stamp = fileStamp(at: package.redactionsJSON) else { return cachedRedactions }
        if stamp.mtime == nil && stamp.size == nil {
            cachedRedactionsStamp = stamp
            cachedRedactions = []
            return []
        }
        if let cachedStamp = cachedRedactionsStamp,
           cachedStamp.mtime == stamp.mtime,
           cachedStamp.size == stamp.size {
            return cachedRedactions
        }
        do {
            let loaded = try package.loadRedactions()
            cachedRedactionsStamp = stamp
            cachedRedactions = loaded
            return loaded
        } catch {
            Self.logger.error("解析 redactions.json 失败：\(error.localizedDescription, privacy: .public)")
            return cachedRedactions
        }
    }

    private func loadCachedCallouts(in package: ProjectPackage) -> [CalloutAnnotation] {
        guard let stamp = fileStamp(at: package.calloutsJSON) else { return cachedCallouts }
        if stamp.mtime == nil && stamp.size == nil {
            cachedCalloutsStamp = stamp
            cachedCallouts = []
            return []
        }
        if let cachedStamp = cachedCalloutsStamp,
           cachedStamp.mtime == stamp.mtime,
           cachedStamp.size == stamp.size {
            return cachedCallouts
        }
        do {
            let loaded = try package.loadCallouts()
            cachedCalloutsStamp = stamp
            cachedCallouts = loaded
            return loaded
        } catch {
            Self.logger.error("解析 callouts.json 失败：\(error.localizedDescription, privacy: .public)")
            return cachedCallouts
        }
    }

    private func loadCachedSubtitleCues(transcript: Transcript, timeline: Timeline) -> [SubtitleCue] {
        if cachedSubtitleTranscript == transcript && cachedSubtitleTimeline == timeline {
            return cachedSubtitleCues
        }
        let cues = SubtitleGenerator.generate(transcript: transcript, timeline: timeline).cues
        cachedSubtitleTranscript = transcript
        cachedSubtitleTimeline = timeline
        cachedSubtitleCues = cues
        return cues
    }

    private func loadCachedChapters(
        package: ProjectPackage,
        timeline: Timeline,
        transcript: Transcript
    ) -> [VideoChapter] {
        if cachedChapterTranscript == transcript && cachedChapterTimeline == timeline {
            return cachedChapters
        }
        let script: ScriptDocument?
        let telemetry: PrompterTelemetry?
        do {
            script = try package.loadScript()
        } catch {
            Self.logger.error("解析 script.json 失败：\(error.localizedDescription, privacy: .public)")
            script = nil
        }
        do {
            telemetry = try package.loadPrompterTelemetry()
        } catch {
            Self.logger.error("解析 prompter_telemetry.json 失败：\(error.localizedDescription, privacy: .public)")
            telemetry = nil
        }
        let generated = ChapterGenerator.generate(
            timeline: timeline,
            transcript: transcript,
            script: script,
            telemetry: telemetry
        )
        cachedChapterTranscript = transcript
        cachedChapterTimeline = timeline
        cachedChapters = generated
        return generated
    }

    private func loadCustomWallpaper(for style: Style, in package: ProjectPackage) -> CGImage? {
        guard style.wallpaper.hasPrefix("assets/") || style.wallpaper.hasPrefix("media/") else {
            return nil
        }
        return cachedStaticImage(relativePath: style.wallpaper, in: package)
    }

    private func cachedStaticImage(relativePath: String, in package: ProjectPackage) -> CGImage? {
        if let cached = staticImages[relativePath] {
            return cached
        }
        guard let loaded = MediaTrackImageLoader.loadCGImage(relativePath: relativePath, in: package) else {
            return nil
        }
        staticImages[relativePath] = loaded
        return loaded
    }

    nonisolated private static func makeImageCompletion(
        _ continuation: CheckedContinuation<CGImage?, Never>
    ) -> @Sendable (CGImage?, CMTime, (any Error)?) -> Void {
        { image, _, _ in
            continuation.resume(returning: image)
        }
    }
}
