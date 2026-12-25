import Foundation

/// 视频章节条目（同时保存源时间与剪后成片时间）。
public struct VideoChapter: Codable, Equatable, Sendable, Identifiable {

    public let id: String
    public let title: String
    public let sourceStartUs: Int64
    public let outputStartUs: Int64
    /// 来源：`"prompter_telemetry"` / `"silence_boundary"` / `"segment_reason"`。
    public let source: String

    public init(
        id: String,
        title: String,
        sourceStartUs: Int64,
        outputStartUs: Int64,
        source: String
    ) {
        self.id = id
        self.title = title
        self.sourceStartUs = sourceStartUs
        self.outputStartUs = outputStartUs
        self.source = source
    }
}

/// 自动章节生成器：优先使用提词器遥测章节标记，无脚本时按长停顿边界生成章节。
public enum ChapterGenerator {

    public static func generate(
        timeline: Timeline,
        transcript: Transcript?,
        script: ScriptDocument?,
        telemetry: PrompterTelemetry?,
        minGapUs: Int64 = AppConstants.chapterDefaultGapUs
    ) -> [VideoChapter] {
        let keepSegments = timeline.segments
            .filter { $0.status == .keep && $0.range.isOrdered }
            .sorted { $0.sourceStartUs < $1.sourceStartUs }
        guard let firstKeep = keepSegments.first else { return [] }

        var chapters: [VideoChapter] = []

        // 1. 优先复用录制期提词器章节标记。
        if let markers = telemetry?.chapterMarkers, !markers.isEmpty {
            let sortedMarkers = markers.sorted { $0.timeUs < $1.timeUs }
            for marker in sortedMarkers {
                guard let outputUs = SubtitleGenerator.mapSourceToOutputUs(marker.timeUs, timeline: timeline) else {
                    continue
                }
                let title = marker.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                if let last = chapters.last, outputUs - last.outputStartUs < 1_000_000 {
                    continue
                }
                chapters.append(VideoChapter(
                    id: String(format: "ch_%04d", chapters.count + 1),
                    title: title,
                    sourceStartUs: marker.timeUs,
                    outputStartUs: outputUs,
                    source: "prompter_telemetry"
                ))
            }
            if !chapters.isEmpty && chapters[0].outputStartUs > 500_000 {
                let openingTitle = script?.chapters.first ?? script?.title ?? "开场"
                chapters.insert(VideoChapter(
                    id: "ch_0000",
                    title: openingTitle,
                    sourceStartUs: firstKeep.sourceStartUs,
                    outputStartUs: 0,
                    source: "prompter_telemetry"
                ), at: 0)
            }
            if !chapters.isEmpty {
                return reindexed(chapters)
            }
        }

        // 2. 无遥测标记时，按保留段内的长静音停顿或段理由自动划分。
        let openingTitle = snippetTitle(
            afterUs: firstKeep.sourceStartUs,
            transcript: transcript,
            fallback: script?.chapters.first ?? firstKeep.reason ?? "开场"
        )
        chapters.append(VideoChapter(
            id: "ch_0001",
            title: openingTitle,
            sourceStartUs: firstKeep.sourceStartUs,
            outputStartUs: 0,
            source: "silence_boundary"
        ))

        if let silences = transcript?.silences, !silences.isEmpty {
            for silence in silences.sorted(by: { $0.startUs < $1.startUs }) {
                guard silence.endUs - silence.startUs >= minGapUs else { continue }
                let boundaryUs = silence.endUs
                guard let outputUs = SubtitleGenerator.mapSourceToOutputUs(boundaryUs, timeline: timeline) else {
                    continue
                }
                guard let last = chapters.last, outputUs - last.outputStartUs >= 5_000_000 else {
                    continue
                }
                let title = snippetTitle(
                    afterUs: boundaryUs,
                    transcript: transcript,
                    fallback: "第 \(chapters.count + 1) 部分"
                )
                chapters.append(VideoChapter(
                    id: String(format: "ch_%04d", chapters.count + 1),
                    title: title,
                    sourceStartUs: boundaryUs,
                    outputStartUs: outputUs,
                    source: "silence_boundary"
                ))
            }
        }

        if chapters.count == 1 && keepSegments.count > 1 {
            var outputCursor = firstKeep.range.durationUs
            for seg in keepSegments.dropFirst() {
                if let reason = seg.reason?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !reason.isEmpty,
                   reason != "保留片段",
                   reason != "保留内容",
                   outputCursor - (chapters.last?.outputStartUs ?? 0) >= 5_000_000 {
                    chapters.append(VideoChapter(
                        id: String(format: "ch_%04d", chapters.count + 1),
                        title: reason,
                        sourceStartUs: seg.sourceStartUs,
                        outputStartUs: outputCursor,
                        source: "segment_reason"
                    ))
                }
                outputCursor += seg.range.durationUs
            }
        }

        return reindexed(chapters)
    }

    /// 导出 YouTube / B 站章节时间戳文本（`MM:SS 标题` 或 `H:MM:SS 标题`）。
    public static func formatYouTubeTimestamps(_ chapters: [VideoChapter]) -> String {
        chapters.map { chapter in
            "\(formatTimestamp(us: chapter.outputStartUs)) \(chapter.title)"
        }.joined(separator: "\n")
    }

    private static func formatTimestamp(us: Int64) -> String {
        let totalSec = max(0, us) / 1_000_000
        let sec = totalSec % 60
        let totalMin = totalSec / 60
        let min = totalMin % 60
        let hours = totalMin / 60
        if hours > 0 {
            return String(format: "%lld:%02lld:%02lld", hours, min, sec)
        }
        return String(format: "%02lld:%02lld", min, sec)
    }

    private static func snippetTitle(afterUs us: Int64, transcript: Transcript?, fallback: String) -> String {
        guard let words = transcript?.words else { return fallback }
        let following = words.filter { $0.startUs >= us && $0.startUs <= us + 6_000_000 }
        guard !following.isEmpty else { return fallback }
        let edgeTrim = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "，,。！？!?；;：:、"))
        let combined = following.prefix(6).map(\.text).joined()
            .trimmingCharacters(in: edgeTrim)
        guard !combined.isEmpty else { return fallback }
        if combined.count <= 14 { return combined }
        return String(combined.prefix(14)).trimmingCharacters(in: edgeTrim)
    }

    private static func reindexed(_ list: [VideoChapter]) -> [VideoChapter] {
        list.enumerated().map { idx, ch in
            VideoChapter(
                id: String(format: "ch_%04d", idx + 1),
                title: ch.title,
                sourceStartUs: ch.sourceStartUs,
                outputStartUs: ch.outputStartUs,
                source: ch.source
            )
        }
    }
}
