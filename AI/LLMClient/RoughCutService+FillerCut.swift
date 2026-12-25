import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

extension RoughCutService {

    /// 本地一键去口头禅（复用 `FillerWordDetector` + `RoughCutApplier` + `TimelineSnapshotStore`）。
    ///
    /// - 严格保护点击/按键活动重叠词（避免剪掉操作过程画面）；
    /// - 仅在时间线确有变更时写入撤销快照并原子落盘（D5 / D8）。
    public static func runOfflineFillerCut(
        package: ProjectPackage,
        includeContextual: Bool = false,
        protectActiveInteractions: Bool = true
    ) throws -> RoughCutReport {
        let project = try package.loadProject()
        let transcript = try package.loadTranscript()
        let events = FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path)
            ? try package.loadMouseEvents()
            : []
        let defaultLayout = Self.defaultLayout(for: project)

        let baseTimeline: Timeline
        if FileManager.default.fileExists(atPath: package.timelineJSON.path) {
            baseTimeline = try JSONDecoder().decode(Timeline.self, from: package.loadTimelineData())
        } else {
            baseTimeline = Timeline(segments: [
                Segment(
                    id: "seg_0001",
                    sourceStartUs: 0,
                    sourceEndUs: project.sourceDurationUs,
                    status: .keep,
                    layout: defaultLayout,
                    audioFadeUs: AppConstants.audioCrossfadeUs
                )
            ])
        }

        let suggestion = FillerWordDetector.buildRoughCutSuggestion(
            from: transcript,
            mouseEvents: events,
            includeContextual: includeContextual,
            protectActiveInteractions: protectActiveInteractions
        )

        if suggestion.actions.isEmpty {
            let cuts = baseTimeline.segments.filter { $0.status == .cut }.count
            return RoughCutReport(
                mode: "offline_filler",
                segmentCount: baseTimeline.segments.count,
                cutCount: cuts,
                zoomCount: baseTimeline.zooms.count,
                timelineDurationUs: baseTimeline.timelineDurationUs,
                summary: suggestion.summary
            )
        }

        let (newTimeline, _) = try RoughCutApplier.apply(
            suggestion,
            to: transcript,
            baseTimeline: baseTimeline,
            sourceDurationUs: project.sourceDurationUs,
            defaultLayout: defaultLayout
        )

        if newTimeline != baseTimeline {
            let store = TimelineSnapshotStore(package: package)
            _ = try store.commit(newTimeline, sourceDurationUs: project.sourceDurationUs)
        }

        let cuts = newTimeline.segments.filter { $0.status == .cut }.count
        return RoughCutReport(
            mode: "offline_filler",
            segmentCount: newTimeline.segments.count,
            cutCount: cuts,
            zoomCount: newTimeline.zooms.count,
            timelineDurationUs: newTimeline.timelineDurationUs,
            summary: suggestion.summary
        )
    }
}
