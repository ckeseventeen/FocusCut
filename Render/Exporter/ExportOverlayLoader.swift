import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 导出与审片帧共用的严格叠加层数据（隐私打码、标注框、烧录字幕与顶部章节）。
public struct ExportOverlayData: Sendable {
    public let redactions: [RedactionRegion]
    public let callouts: [CalloutAnnotation]
    public let subtitleCues: [SubtitleCue]
    public let chapters: [VideoChapter]

    public init(
        redactions: [RedactionRegion],
        callouts: [CalloutAnnotation],
        subtitleCues: [SubtitleCue],
        chapters: [VideoChapter]
    ) {
        self.redactions = redactions
        self.callouts = callouts
        self.subtitleCues = subtitleCues
        self.chapters = chapters
    }

    /// 严格加载打码、标注、字幕与章节数据；任一已存在文件损坏时直接抛出错误。
    public static func load(
        package: ProjectPackage,
        project: Project,
        timeline: Timeline
    ) throws -> ExportOverlayData {
        let redactions = try package.loadRedactions()
        let callouts = try package.loadCallouts()
        let needsTranscript = project.style.subtitlesBurnEnabled || project.style.chapterBarEnabled
        let loadedTranscript: Transcript? = (needsTranscript && FileManager.default.fileExists(atPath: package.transcriptJSON.path))
            ? try package.loadTranscript()
            : nil
        let subtitleCues: [SubtitleCue] = project.style.subtitlesBurnEnabled
            ? (loadedTranscript.map { SubtitleGenerator.generate(transcript: $0, timeline: timeline).cues } ?? [])
            : []
        let chapters: [VideoChapter] = project.style.chapterBarEnabled
            ? ChapterGenerator.generate(
                timeline: timeline,
                transcript: loadedTranscript,
                script: try package.loadScript(),
                telemetry: try package.loadPrompterTelemetry()
            )
            : []
        return ExportOverlayData(
            redactions: redactions,
            callouts: callouts,
            subtitleCues: subtitleCues,
            chapters: chapters
        )
    }
}
