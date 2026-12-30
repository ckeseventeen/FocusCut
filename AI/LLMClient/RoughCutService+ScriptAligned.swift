import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 脚本对齐粗剪专属错误。
public enum ScriptRoughCutError: LocalizedError, Sendable {
    case missingScript

    public var errorDescription: String? {
        switch self {
        case .missingScript:
            return "当前工程未保存提词器脚本（data/script.json），请先在录制控制台输入脚本后再使用脚本粗剪。"
        }
    }
}

extension RoughCutService {

    /// 本地一键脚本对齐粗剪：
    /// 1. 读取工程内的 `data/script.json` 与可选 `data/prompter_telemetry.json`；
    /// 2. 识别卡壳 NG 重录并保护自由发挥区间，同时按脚本术语表修正逐字稿拼写；
    /// 3. 通过 `RoughCutApplier` 与 `TimelineSnapshotStore` 校验后原子落盘（保留撤销快照）。
    public static func runScriptAlignedRoughCut(package: ProjectPackage) throws -> RoughCutReport {
        let project = try package.loadProject()
        let transcript = try package.loadTranscript()
        guard let script = try package.loadScript() else {
            throw ScriptRoughCutError.missingScript
        }
        let telemetry = try? package.loadPrompterTelemetry()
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

        let suggestion = ScriptAlignedRoughCut.analyze(
            transcript: transcript,
            script: script,
            telemetry: telemetry
        )

        if suggestion.actions.isEmpty {
            let cuts = baseTimeline.segments.filter { $0.status == .cut }.count
            return RoughCutReport(
                mode: "script_aligned",
                segmentCount: baseTimeline.segments.count,
                cutCount: cuts,
                zoomCount: baseTimeline.zooms.count,
                timelineDurationUs: baseTimeline.timelineDurationUs,
                summary: suggestion.summary
            )
        }

        let (newTimeline, newTranscript) = try RoughCutApplier.apply(
            suggestion,
            to: transcript,
            baseTimeline: baseTimeline,
            sourceDurationUs: project.sourceDurationUs,
            defaultLayout: defaultLayout
        )

        let timelineChanged = newTimeline != baseTimeline
        let transcriptChanged = newTranscript != transcript
        if timelineChanged || transcriptChanged {
            let store = TimelineSnapshotStore(package: package)
            try store.commit(
                newTimeline,
                sourceDurationUs: project.sourceDurationUs,
                transcript: transcriptChanged ? newTranscript : nil
            )
        }

        let cuts = newTimeline.segments.filter { $0.status == .cut }.count
        return RoughCutReport(
            mode: "script_aligned",
            segmentCount: newTimeline.segments.count,
            cutCount: cuts,
            zoomCount: newTimeline.zooms.count,
            timelineDurationUs: newTimeline.timelineDurationUs,
            summary: suggestion.summary
        )
    }
}
