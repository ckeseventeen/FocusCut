import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

extension RoughCutService {

    /// 不调用网络的一键去静音粗剪：在保留既有手动剪辑、段落布局与用户缩放的前提下叠加裁切长静音（D5 / D8）。
    public static func runOfflineSilenceCut(package: ProjectPackage) throws -> RoughCutReport {
        let project = try package.loadProject()
        guard let micTrack = project.tracks.first(where: { $0.type == .microphone }) else {
            throw TranscriptionError.missingMicrophoneTrack
        }

        let wave = try package.loadWave(for: micTrack)
        let startOffsetUs = max(0, micTrack.startOffsetUs)
        let silences = OnDeviceSpeechTranscriber.shiftAndClamp(
            SilenceDetector.detect(in: wave),
            offsetUs: startOffsetUs,
            maxDurationUs: project.sourceDurationUs
        )

        let words: [Word]
        if FileManager.default.fileExists(atPath: package.transcriptJSON.path) {
            words = try package.loadTranscript().words
        } else {
            words = []
        }

        let defaultLayout = Self.defaultLayout(for: project)
        let timelineExisted = FileManager.default.fileExists(atPath: package.timelineJSON.path)
        let baseTimeline: Timeline
        if timelineExisted {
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

        var timeline = AutoSilenceCutter.buildTimeline(
            sourceDurationUs: project.sourceDurationUs,
            silences: silences,
            words: words,
            defaultLayout: defaultLayout,
            baseTimeline: baseTimeline
        )

        // 仅在原有时间线尚无缩放时按鼠标事件初始化缩放，绝不覆盖用户手动精调的缩放块。
        if baseTimeline.zooms.isEmpty && FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path) {
            let events = try package.loadMouseEvents()
            if !events.isEmpty {
                let keepRanges = timeline.segments.filter { $0.status == .keep }.map(\.range)
                timeline.zooms = ZoomClusterer.generateZooms(
                    from: events,
                    sourceDurationUs: project.sourceDurationUs,
                    keepRanges: keepRanges,
                    portraitAvoidance: ZoomClusterer.PortraitAvoidance.from(style: project.style)
                )
            }
        }

        let changed = !timelineExisted || timeline != baseTimeline
        if !changed {
            let existingCuts = timeline.segments.filter { $0.status == .cut }.count
            return RoughCutReport(
                mode: "offline_silence",
                segmentCount: timeline.segments.count,
                cutCount: existingCuts,
                zoomCount: timeline.zooms.count,
                timelineDurationUs: timeline.timelineDurationUs,
                summary: "未检测到超过 0.9 秒的长停顿，时间线保持不变"
            )
        }

        let store = TimelineSnapshotStore(package: package)
        try store.commit(timeline, sourceDurationUs: project.sourceDurationUs)

        let cuts = timeline.segments.filter { $0.status == .cut }.count
        return RoughCutReport(
            mode: "offline_silence",
            segmentCount: timeline.segments.count,
            cutCount: cuts,
            zoomCount: timeline.zooms.count,
            timelineDurationUs: timeline.timelineDurationUs,
            summary: "离线去静音完成：当前共 \(cuts) 段删减区间"
        )
    }
}
