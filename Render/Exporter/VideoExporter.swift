import Foundation
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 导出编码规格与目标分辨率。
public struct VideoExportConfig: Sendable {
    public let width: Int
    public let height: Int
    public let fps: Int
    public let useHEVC: Bool
    public let portraitQuality: PortraitSegmenter.Quality

    public init(width: Int, height: Int, fps: Int, useHEVC: Bool, portraitQuality: PortraitSegmenter.Quality) {
        self.width = width
        self.height = height
        self.fps = fps
        self.useHEVC = useHEVC
        self.portraitQuality = portraitQuality
    }

    public static let hd1080p60 = VideoExportConfig(
        width: 1920,
        height: 1080,
        fps: AppConstants.defaultFrameRate,
        useHEVC: false,
        portraitQuality: .exportAccurate
    )

    public static let uhd4k60 = VideoExportConfig(
        width: 3840,
        height: 2160,
        fps: AppConstants.defaultFrameRate,
        useHEVC: true,
        portraitQuality: .exportAccurate
    )
}

/// 导出过程错误。
public enum VideoExportError: Error, Sendable, CustomStringConvertible {
    case emptyKeepTimeline
    case cannotCreateWriter(String)
    case audioDecodingFailed(String)
    case pixelBufferCreationFailed
    case writerFailed(String)
    case cancelled

    public var description: String {
        switch self {
        case .emptyKeepTimeline: return "没有可导出的保留片段（全部被剪掉了）"
        case .cannotCreateWriter(let why): return "无法创建视频写入器：\(why)"
        case .audioDecodingFailed(let why): return "无法处理素材音频：\(why)"
        case .pixelBufferCreationFailed: return "像素缓冲区创建失败"
        case .writerFailed(let why): return "视频编码失败：\(why)"
        case .cancelled: return "导出已取消"
        }
    }
}

/// VideoToolbox 硬件编码 MP4 导出器（1080p / 4K 60fps + 切点交叉淡化音频，音视频同步交织写入）。
public enum VideoExporter {

    public static func exportMP4(
        package: ProjectPackage,
        project: Project,
        timeline: Timeline,
        events: [MouseEvent],
        config: VideoExportConfig,
        outputURL: URL,
        normalizeLoudness: Bool = true,
        onProgress: (@Sendable (Int64, Int64, Int64) -> Void)? = nil
    ) async throws -> Int {
        let keepSegments = timeline.segments.filter { $0.status == .keep && $0.range.isOrdered }
        let totalOutUs = timeline.timelineDurationUs
        guard !keepSegments.isEmpty, totalOutUs > 0 else {
            throw VideoExportError.emptyKeepTimeline
        }

        try ExportService.validateOutputURL(outputURL, package: package)
        let manager = FileManager.default
        try manager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporaryURL = ExportFileTransaction.temporaryURL(for: outputURL)

        let writer: AVAssetWriter
        do {
            // 当前 macOS 的 AVAssetWriter 不接受 AAC 与 public.mpeg-4 的组合，
            // 但支持同属 MPEG-4 家族的 .m4v；成功后再原子发布到用户选定路径。
            writer = try AVAssetWriter(outputURL: temporaryURL, fileType: .m4v)
        } catch {
            throw VideoExportError.cannotCreateWriter(error.localizedDescription)
        }

        let codec: AVVideoCodecType = config.useHEVC ? .hevc : .h264
        let bitRate = config.width >= 3840 ? 28_000_000 : 12_000_000
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: config.width,
            AVVideoHeightKey: config.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: config.fps,
                AVVideoMaxKeyFrameIntervalKey: config.fps * 2
            ]
        ]

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw VideoExportError.cannotCreateWriter("无法添加视频输入轨")
        }
        writer.add(videoInput)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: config.width,
                kCVPixelBufferHeightKey as String: config.height
            ]
        )

        let processedWave = try await prepareProcessedAudio(
            package: package,
            project: project,
            timeline: timeline,
            normalizeLoudness: normalizeLoudness
        )
        let audioPump: AudioFeedPump?
        if let processedWave, processedWave.frameCount > 0 {
            let bitrate = processedWave.channels >= 2 ? 128_000 : 96_000
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: processedWave.sampleRate,
                AVNumberOfChannelsKey: processedWave.channels,
                AVEncoderBitRateKey: bitrate
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = false
            if writer.canAdd(aInput) {
                writer.add(aInput)
                audioPump = try AudioFeedPump(wave: processedWave, input: aInput, writer: writer)
            } else {
                throw VideoExportError.cannotCreateWriter(
                    "无法添加音频输入轨（\(processedWave.sampleRate) Hz，\(processedWave.channels) 声道，\(processedWave.frameCount) 帧）"
                )
            }
        } else {
            audioPump = nil
        }

        let screenCursor = try await makeVideoCursor(for: .macScreen, package: package, project: project)
        let iosCursor = try await makeVideoCursor(for: .iosScreen, package: package, project: project)
        let cameraCursor = try await makeVideoCursor(for: .camera, package: package, project: project)
        let staticScreen = MediaTrackImageLoader.loadStaticTrackImage(for: .macScreen, package: package, project: project)
        let staticIOS = MediaTrackImageLoader.loadStaticTrackImage(for: .iosScreen, package: package, project: project)
        let staticCamera = MediaTrackImageLoader.loadStaticTrackImage(for: .camera, package: package, project: project)
        let customWallpaper = MediaTrackImageLoader.loadCustomWallpaper(for: project.style, in: package)

        guard writer.startWriting() else {
            let error = VideoExportError.writerFailed(writer.error?.localizedDescription ?? "启动写入失败")
            try ExportFileTransaction.discard(temporaryURL: temporaryURL, because: error)
            throw error
        }
        writer.startSession(atSourceTime: .zero)

        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        let backdropCache = FrameBackdropCache()
        let smoothedCursor = CursorSmoother.smoothedSamples(from: events)
        let redactions = (try? package.loadRedactions()) ?? []
        let loadedTranscript = (project.style.subtitlesBurnEnabled || project.style.chapterBarEnabled)
            ? (try? package.loadTranscript())
            : nil
        let subtitleCues: [SubtitleCue] = project.style.subtitlesBurnEnabled
            ? (loadedTranscript.map { SubtitleGenerator.generate(transcript: $0, timeline: timeline).cues } ?? [])
            : []
        let chapters: [VideoChapter] = project.style.chapterBarEnabled
            ? ChapterGenerator.generate(
                timeline: timeline,
                transcript: loadedTranscript,
                script: try? package.loadScript(),
                telemetry: try? package.loadPrompterTelemetry()
            )
            : []
        let clock = FrameClock(fps: config.fps)
        let outputSize = CGSize(width: config.width, height: config.height)
        let exportStartedAt = Date()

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

                    // 音视频同步交织推进，音频播完立即 markFinished 防止 interleaver 死锁。
                    try audioPump?.pumpUpTo(targetUs: outUs + 100_000)

                    var waitStart = Date()
                    while !videoInput.isReadyForMoreMediaData {
                        if Task.isCancelled {
                            throw VideoExportError.cancelled
                        }
                        guard writer.status == .writing else {
                            throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "写入状态异常")
                        }
                        if try audioPump?.pumpNextChunkIfReady() == true {
                            waitStart = Date()
                            continue
                        }
                        if Date().timeIntervalSince(waitStart) > 30 {
                            throw VideoExportError.writerFailed("视频编码器等待就绪超时")
                        }
                        try await Task.sleep(nanoseconds: 1_000_000)
                    }

                    let screenCG = try screenCursor?.image(atSourceUs: sourceUs, context: ciContext) ?? staticScreen
                    let iosCG = try iosCursor?.image(atSourceUs: sourceUs, context: ciContext) ?? staticIOS
                    let cameraCG = try cameraCursor?.image(atSourceUs: sourceUs, context: ciContext) ?? staticCamera

                    guard let pool = adaptor.pixelBufferPool else {
                        throw VideoExportError.pixelBufferCreationFailed
                    }

                    var pixelBuffer: CVPixelBuffer?
                    let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
                    guard status == kCVReturnSuccess, let pb = pixelBuffer else {
                        throw VideoExportError.pixelBufferCreationFailed
                    }

                    let activeSubtitle = subtitleCues.isEmpty
                        ? nil
                        : SubtitleGenerator.activeCue(atSourceUs: sourceUs, cues: subtitleCues)?.text
                    guard FrameCanvasRenderer.render(
                        into: pb,
                        sourceUs: sourceUs,
                        outputSize: outputSize,
                        project: project,
                        timeline: timeline,
                        screenImage: screenCG,
                        iosImage: iosCG,
                        cameraImage: cameraCG,
                        wallpaperImage: customWallpaper,
                        events: events,
                        smoothedCursorSamples: smoothedCursor,
                        portraitQuality: config.portraitQuality,
                        context: ciContext,
                        backdropCache: backdropCache,
                        redactions: redactions,
                        subtitleText: activeSubtitle,
                        chapters: chapters
                    ) else {
                        throw VideoExportError.pixelBufferCreationFailed
                    }
                    let pts = CMTime(value: outUs, timescale: 1_000_000)
                    if !adaptor.append(pb, withPresentationTime: pts) {
                        throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "写入视频帧失败")
                    }

                    frameCount += 1
                    if frameCount % 15 == 0 {
                        let elapsedSec = max(0.01, Date().timeIntervalSince(exportStartedAt))
                        let progressRatio = Double(outUs) / Double(max(1, totalOutUs))
                        let remainingUs: Int64 = progressRatio > 0.01
                            ? Int64((elapsedSec / progressRatio - elapsedSec) * 1_000_000.0)
                            : totalOutUs
                        onProgress?(outUs, totalOutUs, max(0, remainingUs))
                    }
                }
                timelineUs += segment.range.durationUs
            }

            guard writer.status == .writing else {
                throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "视频写入器提前失败")
            }
            videoInput.markAsFinished()
            if let audioPump {
                try await audioPump.flushRemaining()
                audioPump.markFinished()
            }

            guard writer.status == .writing else {
                throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "封装前写入器状态异常")
            }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                writer.finishWriting {
                    cont.resume()
                }
            }
            if writer.status != .completed {
                throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "结束写入失败")
            }
        } catch {
            if writer.status == .writing {
                writer.cancelWriting()
            }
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

    private static func prepareProcessedAudio(
        package: ProjectPackage,
        project: Project,
        timeline: Timeline,
        normalizeLoudness: Bool
    ) async throws -> PCMWaveFile? {
        var sources: [AudioCrossfadeRenderer.Source] = []
        let micGain = project.style.micMuted ? 0.0 : max(0.0, project.style.micVolume)
        let sysGain = project.style.systemAudioMuted ? 0.0 : max(0.0, project.style.systemAudioVolume)

        let audioTracks = project.tracks.filter { $0.type == .microphone || $0.type == .systemAudio }
        for track in audioTracks {
            let gain = track.type == .microphone ? micGain : sysGain
            guard gain > 0.001 else { continue }
            let url = package.trackURL(track)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw VideoExportError.cannotCreateWriter("缺少声明的音频轨文件：\(track.file)")
            }
            if track.file.lowercased().hasSuffix(".wav") {
                sources.append(.init(wave: try package.loadWave(for: track), startOffsetUs: track.startOffsetUs, gain: gain))
            } else if let wave = try await AudioTrackDecoder.decode(from: url) {
                sources.append(.init(wave: wave, startOffsetUs: track.startOffsetUs, gain: gain))
            }
        }

        // 导入视频自动提取的“视频原声”已对应主画面文件，避免同一条音频混入两次。
        let extractedPrimaryAudio = project.tracks.contains {
            $0.type == .microphone && $0.device == "视频原声"
        }
        let primaryVisualType = [TrackType.macScreen, .iosScreen, .camera]
            .first { type in project.tracks.contains { $0.type == type && MediaTrackImageLoader.isVideoTrack($0) } }
        if sysGain > 0.001 {
            for track in project.tracks where
                [.macScreen, .iosScreen, .camera].contains(track.type)
                    && MediaTrackImageLoader.isVideoTrack(track)
            {
                if extractedPrimaryAudio && track.type == primaryVisualType { continue }
                let url = package.trackURL(track)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw VideoExportError.cannotCreateWriter("缺少声明的视频轨文件：\(track.file)")
                }
                if let wave = try await AudioTrackDecoder.decode(from: url) {
                    sources.append(.init(wave: wave, startOffsetUs: track.startOffsetUs, gain: sysGain))
                }
            }
        }

        guard !sources.isEmpty else { return nil }
        let rendered = AudioCrossfadeRenderer.render(timeline: timeline, sources: sources)
        return normalizeLoudness ? AudioLoudnessNormalizer.normalize(rendered).wave : rendered
    }

    private static func makeVideoCursor(
        for type: TrackType,
        package: ProjectPackage,
        project: Project
    ) async throws -> SequentialVideoFrameCursor? {
        guard let track = project.tracks.first(where: { $0.type == type }),
              MediaTrackImageLoader.isVideoTrack(track) else {
            return nil
        }
        let url = package.trackURL(track)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw VideoExportError.cannotCreateWriter("缺少声明的视频轨文件：\(track.file)")
        }
        return try await SequentialVideoFrameCursor.create(url: url, startOffsetUs: track.startOffsetUs)
    }
}
