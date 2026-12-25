import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 统一导出预设（对齐 UI 与 CLI 参数）。
public enum ExportFormatPreset: String, CaseIterable, Codable, Sendable {
    case mp4_1080p60
    case mp4_4k60
    case mp4_3x4
    case wav
    case gif
    case fcpxml
    case srt

    public var defaultFileExtension: String {
        switch self {
        case .mp4_1080p60, .mp4_4k60, .mp4_3x4: return "mp4"
        case .wav: return "wav"
        case .gif: return "gif"
        case .fcpxml: return "fcpxml"
        case .srt: return "srt"
        }
    }
}

/// 导出耗时与产物的结构化测量报告（spec.md §4：`export --measure`）。
public struct ExportReport: Codable, Equatable, Sendable {
    public let format: String
    public let outputPath: String
    public let timelineDurationUs: Int64
    public let exportDurationMs: Int64
    public let outputBytes: Int64
    public let frameCount: Int
    public let averageFps: Double

    public init(
        format: String,
        outputPath: String,
        timelineDurationUs: Int64,
        exportDurationMs: Int64,
        outputBytes: Int64,
        frameCount: Int,
        averageFps: Double
    ) {
        self.format = format
        self.outputPath = outputPath
        self.timelineDurationUs = timelineDurationUs
        self.exportDurationMs = exportDurationMs
        self.outputBytes = outputBytes
        self.frameCount = frameCount
        self.averageFps = averageFps
    }
}

/// 统一导出服务（D8 校验前置 + 多格式导出）。
public enum ExportService {

    public enum ServiceError: Error, Sendable {
        case invalidTimeline([EDLValidationError])
    }

    /// 导出工程为 MP4 / GIF / FCPXML。校验不通过直接拒绝，绝不修改 `media/`。
    public static func export(
        package: ProjectPackage,
        preset: ExportFormatPreset,
        outputURL: URL? = nil,
        normalizeLoudness: Bool = true,
        onProgress: (@Sendable (Int64, Int64, Int64) -> Void)? = nil
    ) async throws -> ExportReport {
        let project = try package.loadProject()
        let timelineData = try package.loadTimelineData()
        let validation = EDLValidator.validate(data: timelineData, sourceDurationUs: project.sourceDurationUs)
        guard validation.isValid else {
            throw ServiceError.invalidTimeline(validation.errors)
        }
        let timeline = try JSONDecoder().decode(Timeline.self, from: timelineData)
        let events: [MouseEvent]
        if FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path) {
            events = try package.loadMouseEvents()
        } else {
            events = []
        }

        let destination = outputURL ?? defaultOutputURL(package: package, preset: preset)
        try validateOutputURL(destination, package: package)
        let startTime = Date()
        let framesRendered: Int

        switch preset {
        case .mp4_1080p60:
            framesRendered = try await VideoExporter.exportMP4(
                package: package,
                project: project,
                timeline: timeline,
                events: events,
                config: .hd1080p60,
                outputURL: destination,
                normalizeLoudness: normalizeLoudness,
                onProgress: onProgress
            )
        case .mp4_4k60:
            framesRendered = try await VideoExporter.exportMP4(
                package: package,
                project: project,
                timeline: timeline,
                events: events,
                config: .uhd4k60,
                outputURL: destination,
                normalizeLoudness: normalizeLoudness,
                onProgress: onProgress
            )
        case .mp4_3x4:
            framesRendered = try await VideoExporter.exportMP4(
                package: package,
                project: project,
                timeline: timeline,
                events: events,
                config: .vertical3x4,
                outputURL: destination,
                normalizeLoudness: normalizeLoudness,
                onProgress: onProgress
            )
        case .wav:
            guard let processedWave = try await ExportAudioMixer.prepareProcessedAudio(
                package: package,
                project: project,
                timeline: timeline,
                normalizeLoudness: normalizeLoudness
            ), processedWave.frameCount > 0 else {
                throw VideoExportError.audioDecodingFailed("工程没有可导出的有效音频轨")
            }
            try package.writeAtomically(processedWave.encoded(), to: destination)
            framesRendered = 0
            onProgress?(timeline.timelineDurationUs, timeline.timelineDurationUs, 0)
        case .gif:
            framesRendered = try await GIFExporter.exportGIF(
                package: package,
                project: project,
                timeline: timeline,
                events: events,
                outputURL: destination,
                onProgress: onProgress
            )
        case .fcpxml:
            let xml = FCPXMLExporter.export(
                project: project,
                timeline: timeline,
                projectRootURL: package.root
            )
            try package.writeAtomically(Data(xml.utf8), to: destination)
            framesRendered = 0
            onProgress?(timeline.timelineDurationUs, timeline.timelineDurationUs, 0)
        case .srt:
            guard FileManager.default.fileExists(atPath: package.transcriptJSON.path) else {
                throw VideoExportError.audioDecodingFailed("缺少 data/transcript.json，请先执行转写后再导出 SRT 字幕")
            }
            let transcript = try package.loadTranscript()
            let (cues, _) = SubtitleGenerator.generate(transcript: transcript, timeline: timeline)
            let srt = SubtitleGenerator.formatSRT(cues)
            try package.writeAtomically(Data(srt.utf8), to: destination)
            framesRendered = 0
            onProgress?(timeline.timelineDurationUs, timeline.timelineDurationUs, 0)
        }

        let elapsedMs = max(1, Int64((Date().timeIntervalSince(startTime) * 1_000.0).rounded()))
        let attrs = try FileManager.default.attributesOfItem(atPath: destination.path)
        let sizeBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let avgFps = Double(framesRendered) / (Double(elapsedMs) / 1_000.0)

        return ExportReport(
            format: preset.rawValue,
            outputPath: destination.path,
            timelineDurationUs: timeline.timelineDurationUs,
            exportDurationMs: elapsedMs,
            outputBytes: sizeBytes,
            frameCount: framesRendered,
            averageFps: avgFps
        )
    }

    public static func defaultOutputURL(package: ProjectPackage, preset: ExportFormatPreset) -> URL {
        let baseName = package.root.deletingPathExtension().lastPathComponent
        let suffix: String = switch preset {
        case .mp4_4k60: "_4k"
        case .mp4_1080p60: "_1080p"
        case .mp4_3x4: "_3x4"
        default: ""
        }
        let filename = "\(baseName)\(suffix).\(preset.defaultFileExtension)"
        return package.derivedDirectory.appendingPathComponent(filename)
    }

    /// 校验导出目标路径：拒绝已存在的目录与只读 `media/` 目录内路径（防误删与 D4 保护）。
    public static func validateOutputURL(_ outputURL: URL, package: ProjectPackage) throws {
        let trimmed = outputURL.path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else {
            throw VideoExportError.cannotCreateWriter("导出路径非法：\(outputURL.path)")
        }

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: outputURL.path, isDirectory: &isDir), isDir.boolValue {
            throw VideoExportError.cannotCreateWriter("导出目标不能是已存在的目录：\(outputURL.path)")
        }

        let canonicalTarget = outputURL.standardizedFileURL.resolvingSymlinksInPath().path
        let canonicalMedia = package.mediaDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let mediaPrefix = canonicalMedia.hasSuffix("/") ? canonicalMedia : canonicalMedia + "/"
        if canonicalTarget == canonicalMedia || canonicalTarget.hasPrefix(mediaPrefix) {
            throw VideoExportError.cannotCreateWriter("禁止将导出文件写入只读 media/ 目录（D4）")
        }
    }
}
