import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 安全扩展导入工程的时间范围，同时保留用户已有的剪辑决策。
enum MediaImportTimeline {

    static func extended(
        package: ProjectPackage,
        project: Project,
        durationUs: Int64
    ) throws -> Timeline {
        let existing: Timeline
        if FileManager.default.fileExists(atPath: package.timelineJSON.path) {
            let data = try package.loadTimelineData()
            let timeline = try JSONDecoder().decode(Timeline.self, from: data)
            guard EDLValidator.validate(timeline: timeline, sourceDurationUs: project.sourceDurationUs).isValid else {
                throw MediaImportError.unreadableMedia("现有时间线校验失败，无法安全扩展素材时长")
            }
            existing = timeline
        } else {
            existing = Timeline(segments: [Segment(
                id: "seg_0001",
                sourceStartUs: 0,
                sourceEndUs: project.sourceDurationUs,
                status: .keep,
                layout: defaultLayout(for: project),
                audioFadeUs: AppConstants.audioCrossfadeUs
            )])
        }

        guard durationUs > project.sourceDurationUs else { return existing }
        var updated = existing
        if let lastIndex = updated.segments.indices.last,
           updated.segments[lastIndex].status == .keep {
            updated.segments[lastIndex].sourceEndUs = durationUs
        } else {
            updated.segments.append(Segment(
                id: "seg_import_\(UUID().uuidString.prefix(8).lowercased())",
                sourceStartUs: project.sourceDurationUs,
                sourceEndUs: durationUs,
                status: .keep,
                reason: "新增素材时长",
                layout: defaultLayout(for: project),
                audioFadeUs: AppConstants.audioCrossfadeUs
            ))
        }
        return updated
    }

    private static func defaultLayout(for project: Project) -> Layout {
        let hasIOSOnly = project.tracks.contains { $0.type == .iosScreen }
            && !project.tracks.contains { $0.type == .macScreen }
        return hasIOSOnly ? .iosShowcase : .macWithPip
    }
}
