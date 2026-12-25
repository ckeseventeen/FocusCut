import Foundation
import AVFoundation
import CoreGraphics
import CoreImage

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

/// 后台预览渲染工作线程（复用 `AVAssetImageGenerator`、`CIContext` 与 `FrameBackdropCache`，避免阻塞主线程）。
actor PreviewRenderWorker {

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let backdropCache = FrameBackdropCache()
    private var cachedRootPath: String?
    private var assets: [String: AVURLAsset] = [:]
    private var staticImages: [String: CGImage] = [:]

    func resetCache() {
        cachedRootPath = nil
        assets.removeAll()
        staticImages.removeAll()
    }

    func render(_ request: PreviewRenderRequest) async -> CGImage? {
        if cachedRootPath != request.package.root.path {
            cachedRootPath = request.package.root.path
            assets.removeAll()
            staticImages.removeAll()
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
        let redactions = (try? request.package.loadRedactions()) ?? []
        let callouts = (try? request.package.loadCallouts()) ?? []
        let subtitleText: String? = request.project.style.subtitlesBurnEnabled
            ? SubtitleGenerator.activeCue(
                atSourceUs: request.sourceUs,
                cues: SubtitleGenerator.generate(transcript: request.transcript, timeline: request.timeline).cues
            )?.text
            : nil
        let chapters: [VideoChapter] = request.project.style.chapterBarEnabled
            ? ChapterGenerator.generate(
                timeline: request.timeline,
                transcript: request.transcript,
                script: try? request.package.loadScript(),
                telemetry: try? request.package.loadPrompterTelemetry()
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

        let asset: AVURLAsset
        if let existing = assets[url.path] {
            asset = existing
        } else {
            let created = AVURLAsset(url: url)
            assets[url.path] = created
            asset = created
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(value: 100_000, timescale: 1_000_000)
        generator.requestedTimeToleranceAfter = CMTime(value: 100_000, timescale: 1_000_000)
        generator.maximumSize = CGSize(width: 1280, height: 720)

        if type == .camera && sourceUs < track.startOffsetUs {
            return nil
        }
        let mediaUs = max(0, sourceUs - track.startOffsetUs)
        if type == .camera && mediaUs < 2_000_000 {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        let time = CMTime(value: mediaUs, timescale: 1_000_000)
        if let result = try? await generator.image(at: time) {
            return result.image
        }
        return nil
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
}
