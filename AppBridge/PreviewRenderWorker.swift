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
    let cursorIndex: CursorSmoother.CursorEventIndex
    let outputSize: CGSize
    let transcript: Transcript

    init(
        package: ProjectPackage,
        project: Project,
        timeline: Timeline,
        sourceUs: Int64,
        events: [MouseEvent],
        smoothedCursorSamples: [CursorSample],
        cursorIndex: CursorSmoother.CursorEventIndex? = nil,
        outputSize: CGSize,
        transcript: Transcript = Transcript(language: "zh", model: "", words: [])
    ) {
        self.package = package
        self.project = project
        self.timeline = timeline
        self.sourceUs = sourceUs
        self.events = events
        self.smoothedCursorSamples = smoothedCursorSamples
        self.cursorIndex = cursorIndex ?? CursorSmoother.buildIndex(from: events, precomputedSamples: smoothedCursorSamples)
        self.outputSize = outputSize
        self.transcript = transcript
    }
}

/// 后台预览渲染工作线程（带 epoch 防串图重入、并发解帧、inode 文件戳缓存与 LRU 图片上限）。
actor PreviewRenderWorker {

    private struct FileStamp: Equatable {
        let mtime: Date?
        let size: Int64?
        let inode: UInt64?

        var isMissing: Bool { mtime == nil && size == nil && inode == nil }
    }

    private static let logger = Logger(subsystem: "local.focuscut.app", category: "PreviewRenderWorker")
    private static let maxStaticImageCacheCount = 12

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let backdropCache = FrameBackdropCache()
    private var cacheEpoch: UInt64 = 0
    private var cachedRootPath: String?
    private var assets: [String: AVURLAsset] = [:]
    private var generators: [String: AVAssetImageGenerator] = [:]
    private var staticImages: [String: (stamp: FileStamp, image: CGImage)] = [:]
    private var staticImageOrder: [String] = []
    private var cachedRedactionsStamp: FileStamp?
    private var cachedRedactions: [RedactionRegion] = []
    private var cachedCalloutsStamp: FileStamp?
    private var cachedCallouts: [CalloutAnnotation] = []
    private var cachedSubtitleTranscript: Transcript?
    private var cachedSubtitleTimeline: Timeline?
    private var cachedSubtitleCues: [SubtitleCue] = []
    private var cachedChapterTranscript: Transcript?
    private var cachedChapterTimeline: Timeline?
    private var cachedChapterScriptStamp: FileStamp?
    private var cachedChapterTelemetryStamp: FileStamp?
    private var cachedChapters: [VideoChapter] = []

    func resetCache() {
        cacheEpoch &+= 1
        for generator in generators.values {
            generator.cancelAllCGImageGeneration()
        }
        cachedRootPath = nil
        assets.removeAll()
        generators.removeAll()
        staticImages.removeAll()
        staticImageOrder.removeAll()
        cachedRedactionsStamp = nil
        cachedRedactions = []
        cachedCalloutsStamp = nil
        cachedCallouts = []
        cachedSubtitleTranscript = nil
        cachedSubtitleTimeline = nil
        cachedSubtitleCues = []
        cachedChapterTranscript = nil
        cachedChapterTimeline = nil
        cachedChapterScriptStamp = nil
        cachedChapterTelemetryStamp = nil
        cachedChapters = []
    }

    func render(_ request: PreviewRenderRequest) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if cachedRootPath != request.package.root.path {
            resetCache()
            cachedRootPath = request.package.root.path
        }
        let epoch = cacheEpoch

        async let screenTask = extractVisualFrame(
            package: request.package, project: request.project,
            type: .macScreen, sourceUs: request.sourceUs, epoch: epoch
        )
        async let iosTask = extractVisualFrame(
            package: request.package, project: request.project,
            type: .iosScreen, sourceUs: request.sourceUs, epoch: epoch
        )
        async let camTask = extractVisualFrame(
            package: request.package, project: request.project,
            type: .camera, sourceUs: request.sourceUs, epoch: epoch
        )
        let (screenCG, iosCG, camCG) = await (screenTask, iosTask, camTask)
        guard !Task.isCancelled, epoch == cacheEpoch else { return nil }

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
            ? loadCachedChapters(package: request.package, timeline: request.timeline, transcript: request.transcript)
            : []

        return FrameCanvasRenderer.renderFrame(
            sourceUs: request.sourceUs, outputSize: request.outputSize, project: request.project,
            timeline: request.timeline, screenImage: screenCG, iosImage: iosCG, cameraImage: camCG,
            wallpaperImage: wallpaperCG, events: request.events,
            smoothedCursorSamples: request.smoothedCursorSamples, cursorIndex: request.cursorIndex,
            portraitQuality: .preview, context: ciContext, backdropCache: backdropCache,
            redactions: redactions, callouts: callouts, subtitleText: subtitleText, chapters: chapters
        )
    }

    private func extractVisualFrame(
        package: ProjectPackage, project: Project, type: TrackType, sourceUs: Int64, epoch: UInt64
    ) async -> CGImage? {
        guard !Task.isCancelled, epoch == cacheEpoch,
              let track = project.tracks.first(where: { $0.type == type }) else {
            return nil
        }
        if MediaTrackImageLoader.isImageTrack(track) {
            return cachedStaticImage(relativePath: track.file, in: package)
        }
        guard MediaTrackImageLoader.isVideoTrack(track) else { return nil }

        let url = package.trackURL(track)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        let genKey = "\(type.rawValue):\(url.path)"
        let generator: AVAssetImageGenerator
        if let existing = generators[genKey] {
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
            generators[genKey] = created
            generator = created
        }

        if type == .camera && sourceUs < track.startOffsetUs { return nil }
        let mediaUs = max(0, sourceUs - track.startOffsetUs)
        let tolerance = (type == .camera && mediaUs < 2_000_000)
            ? CMTime.zero
            : CMTime(value: 100_000, timescale: 1_000_000)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let time = CMTime(value: mediaUs, timescale: 1_000_000)

        guard !Task.isCancelled, epoch == cacheEpoch else { return nil }
        let image: CGImage? = await withCheckedContinuation { continuation in
            let completion = Self.makeImageCompletion(continuation)
            generator.generateCGImageAsynchronously(for: time, completionHandler: completion)
        }
        guard !Task.isCancelled, epoch == cacheEpoch else { return nil }
        return image
    }

    private func fileStamp(at url: URL) -> FileStamp? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return FileStamp(mtime: nil, size: nil, inode: nil)
        }
        do {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            return FileStamp(
                mtime: attrs[.modificationDate] as? Date,
                size: (attrs[.size] as? NSNumber)?.int64Value,
                inode: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
            )
        } catch {
            Self.logger.error("读取 \(url.lastPathComponent, privacy: .public) 属性失败：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func loadCachedRedactions(in package: ProjectPackage) -> [RedactionRegion] {
        guard let stamp = fileStamp(at: package.redactionsJSON) else { return cachedRedactions }
        if stamp.isMissing {
            cachedRedactionsStamp = stamp
            cachedRedactions = []
            return []
        }
        if cachedRedactionsStamp == stamp { return cachedRedactions }
        do {
            let loaded = try package.loadRedactions()
            cachedRedactionsStamp = stamp
            cachedRedactions = loaded
            return loaded
        } catch {
            // 记录失败文件戳，避免损坏文件以 30fps 持续读盘并刷屏日志。
            cachedRedactionsStamp = stamp
            Self.logger.error("解析 redactions.json 失败：\(error.localizedDescription, privacy: .public)")
            return cachedRedactions
        }
    }

    private func loadCachedCallouts(in package: ProjectPackage) -> [CalloutAnnotation] {
        guard let stamp = fileStamp(at: package.calloutsJSON) else { return cachedCallouts }
        if stamp.isMissing {
            cachedCalloutsStamp = stamp
            cachedCallouts = []
            return []
        }
        if cachedCalloutsStamp == stamp { return cachedCallouts }
        do {
            let loaded = try package.loadCallouts()
            cachedCalloutsStamp = stamp
            cachedCallouts = loaded
            return loaded
        } catch {
            cachedCalloutsStamp = stamp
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
        package: ProjectPackage, timeline: Timeline, transcript: Transcript
    ) -> [VideoChapter] {
        let scriptStamp = fileStamp(at: package.scriptJSON)
        let telemetryStamp = fileStamp(at: package.prompterTelemetryJSON)
        if let scriptStamp, let telemetryStamp,
           cachedChapterTranscript == transcript,
           cachedChapterTimeline == timeline,
           cachedChapterScriptStamp == scriptStamp,
           cachedChapterTelemetryStamp == telemetryStamp {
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
            timeline: timeline, transcript: transcript, script: script, telemetry: telemetry
        )
        cachedChapterTranscript = transcript
        cachedChapterTimeline = timeline
        cachedChapterScriptStamp = scriptStamp
        cachedChapterTelemetryStamp = telemetryStamp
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
        let fullURL = package.root.appendingPathComponent(relativePath).standardizedFileURL
        let key = fullURL.path
        let stamp = fileStamp(at: fullURL) ?? FileStamp(mtime: nil, size: nil, inode: nil)
        if stamp.isMissing {
            staticImages.removeValue(forKey: key)
            staticImageOrder.removeAll { $0 == key }
            return nil
        }
        if let cached = staticImages[key], cached.stamp == stamp {
            staticImageOrder.removeAll { $0 == key }
            staticImageOrder.append(key)
            return cached.image
        }
        guard let loaded = MediaTrackImageLoader.loadCGImage(relativePath: relativePath, in: package) else {
            return nil
        }
        if staticImages[key] == nil && staticImages.count >= Self.maxStaticImageCacheCount,
           let oldest = staticImageOrder.first {
            staticImageOrder.removeFirst()
            staticImages.removeValue(forKey: oldest)
        }
        staticImages[key] = (stamp: stamp, image: loaded)
        staticImageOrder.removeAll { $0 == key }
        staticImageOrder.append(key)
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
