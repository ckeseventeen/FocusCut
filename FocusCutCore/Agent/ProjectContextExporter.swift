import Foundation
import CryptoKit

/// 双指纹乐观锁：确保 Agent 提交的剪辑提案基于最新工程状态。
public struct ProjectFingerprints: Codable, Equatable, Sendable {
    public let projectFingerprint: String
    public let contextFingerprint: String

    public init(projectFingerprint: String, contextFingerprint: String) {
        self.projectFingerprint = projectFingerprint
        self.contextFingerprint = contextFingerprint
    }
}

/// 面向 Agent 阅读的语句摘要（按停顿与句尾标点聚合）。
public struct UtteranceSummary: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let wordStartIndex: Int
    public let wordEndIndex: Int
    public let sourceStartUs: Int64
    public let sourceEndUs: Int64
    public let outputStartUs: Int64?
    public let outputEndUs: Int64?
    public let text: String
    public let averageConfidence: Double
    public let isCut: Bool

    public init(
        id: String,
        wordStartIndex: Int,
        wordEndIndex: Int,
        sourceStartUs: Int64,
        sourceEndUs: Int64,
        outputStartUs: Int64?,
        outputEndUs: Int64?,
        text: String,
        averageConfidence: Double,
        isCut: Bool
    ) {
        self.id = id
        self.wordStartIndex = wordStartIndex
        self.wordEndIndex = wordEndIndex
        self.sourceStartUs = sourceStartUs
        self.sourceEndUs = sourceEndUs
        self.outputStartUs = outputStartUs
        self.outputEndUs = outputEndUs
        self.text = text
        self.averageConfidence = averageConfidence
        self.isCut = isCut
    }
}

/// 键鼠交互活动摘要。
public struct ActivitySummary: Codable, Equatable, Sendable {
    public let clickCount: Int
    public let keystrokeCount: Int
    public let scrollCount: Int
    public let bookmarkCount: Int
    public let clickTimesUs: [Int64]
    public let keystrokeTimesUs: [Int64]

    public init(
        clickCount: Int,
        keystrokeCount: Int,
        scrollCount: Int,
        bookmarkCount: Int,
        clickTimesUs: [Int64],
        keystrokeTimesUs: [Int64]
    ) {
        self.clickCount = clickCount
        self.keystrokeCount = keystrokeCount
        self.scrollCount = scrollCount
        self.bookmarkCount = bookmarkCount
        self.clickTimesUs = clickTimesUs
        self.keystrokeTimesUs = keystrokeTimesUs
    }
}

/// `focuscut-cli context` 输出的完整只读工程上下文快照。
public struct ProjectContextSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let projectPath: String
    public let projectFingerprint: String
    public let contextFingerprint: String
    public let state: String
    public let sourceDurationUs: Int64
    public let timelineDurationUs: Int64
    public let trackCount: Int
    public let tracks: [Track]
    public let utterances: [UtteranceSummary]
    public let fillerCandidates: [FillerCandidate]
    public let silences: [Silence]
    public let idleGaps: [IdleGap]
    public let zooms: [Zoom]
    public let redactions: [RedactionRegion]
    public let chapters: [VideoChapter]
    public let activity: ActivitySummary

    public init(
        schemaVersion: Int,
        projectPath: String,
        projectFingerprint: String,
        contextFingerprint: String,
        state: String,
        sourceDurationUs: Int64,
        timelineDurationUs: Int64,
        trackCount: Int,
        tracks: [Track],
        utterances: [UtteranceSummary],
        fillerCandidates: [FillerCandidate],
        silences: [Silence],
        idleGaps: [IdleGap],
        zooms: [Zoom],
        redactions: [RedactionRegion],
        chapters: [VideoChapter],
        activity: ActivitySummary
    ) {
        self.schemaVersion = schemaVersion
        self.projectPath = projectPath
        self.projectFingerprint = projectFingerprint
        self.contextFingerprint = contextFingerprint
        self.state = state
        self.sourceDurationUs = sourceDurationUs
        self.timelineDurationUs = timelineDurationUs
        self.trackCount = trackCount
        self.tracks = tracks
        self.utterances = utterances
        self.fillerCandidates = fillerCandidates
        self.silences = silences
        self.idleGaps = idleGaps
        self.zooms = zooms
        self.redactions = redactions
        self.chapters = chapters
        self.activity = activity
    }
}

/// 工程上下文与双指纹生成器（严格只读，不修改工程包内任何文件）。
public enum ProjectContextExporter {

    private static let utteranceEnders: Set<Character> = ["。", "！", "？", "!", "?", "；", ";"]

    /// 计算 `projectFingerprint`（工程与时间线）和 `contextFingerprint`（叠加文稿、事件与打码）。
    public static func computeFingerprints(package: ProjectPackage) throws -> ProjectFingerprints {
        let projectBytes = try Data(contentsOf: package.projectJSON)
        let timelineBytes = readIfExists(package.timelineJSON)
        let transcriptBytes = readIfExists(package.transcriptJSON)
        let mouseBytes = readIfExists(package.mouseEventsJSONL)
        let redactionBytes = readIfExists(package.redactionsJSON)

        var projHasher = SHA256()
        projHasher.update(data: projectBytes)
        projHasher.update(data: Data([0]))
        projHasher.update(data: timelineBytes)
        let projHash = hexDigest(projHasher.finalize())

        var ctxHasher = SHA256()
        ctxHasher.update(data: Data(projHash.utf8))
        ctxHasher.update(data: Data([0]))
        ctxHasher.update(data: transcriptBytes)
        ctxHasher.update(data: Data([0]))
        ctxHasher.update(data: mouseBytes)
        ctxHasher.update(data: Data([0]))
        ctxHasher.update(data: redactionBytes)
        let ctxHash = hexDigest(ctxHasher.finalize())

        return ProjectFingerprints(projectFingerprint: projHash, contextFingerprint: ctxHash)
    }

    /// 导出供外部 AI Agent 使用的完整只读上下文 JSON 模型。
    public static func export(package: ProjectPackage) throws -> ProjectContextSnapshot {
        let project = try package.loadProject()
        let fingerprints = try computeFingerprints(package: package)

        let timeline: Timeline
        if FileManager.default.fileExists(atPath: package.timelineJSON.path) {
            timeline = try JSONDecoder().decode(Timeline.self, from: package.loadTimelineData())
        } else {
            timeline = Timeline(segments: [
                Segment(
                    id: "seg_0001",
                    sourceStartUs: 0,
                    sourceEndUs: project.sourceDurationUs,
                    status: .keep,
                    layout: .macWithPip,
                    audioFadeUs: AppConstants.audioCrossfadeUs
                )
            ])
        }

        let transcript = FileManager.default.fileExists(atPath: package.transcriptJSON.path)
            ? try package.loadTranscript()
            : nil
        let events = FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path)
            ? try package.loadMouseEvents()
            : []
        let redactions = try package.loadRedactions()
        let script = try? package.loadScript()
        let telemetry = try? package.loadPrompterTelemetry()

        let words = transcript?.words ?? []
        let silences = transcript?.silences ?? []
        let utterances = buildUtterances(words: words, timeline: timeline)
        let fillers = transcript.map { FillerWordDetector.detect(in: $0, mouseEvents: events) } ?? []
        let idleGaps = IdleGapDetector.detect(
            sourceDurationUs: project.sourceDurationUs,
            mouseEvents: events,
            words: words
        )
        let chapters = ChapterGenerator.generate(
            timeline: timeline,
            transcript: transcript,
            script: script,
            telemetry: telemetry
        )

        let clicks = events.filter { $0.type == .leftDown }.map(\.tUs).sorted()
        let keys = events.filter { $0.type == .keyDown }.map(\.tUs).sorted()
        let scrolls = events.filter { $0.type == .scroll }.count
        let bookmarks = events.filter { $0.type == .zoomBookmark }.count

        return ProjectContextSnapshot(
            schemaVersion: AppConstants.schemaVersion,
            projectPath: package.root.path,
            projectFingerprint: fingerprints.projectFingerprint,
            contextFingerprint: fingerprints.contextFingerprint,
            state: project.state.rawValue,
            sourceDurationUs: project.sourceDurationUs,
            timelineDurationUs: timeline.timelineDurationUs,
            trackCount: project.tracks.count,
            tracks: project.tracks,
            utterances: utterances,
            fillerCandidates: fillers,
            silences: silences,
            idleGaps: idleGaps,
            zooms: timeline.zooms,
            redactions: redactions,
            chapters: chapters,
            activity: ActivitySummary(
                clickCount: clicks.count,
                keystrokeCount: keys.count,
                scrollCount: scrolls,
                bookmarkCount: bookmarks,
                clickTimesUs: clicks,
                keystrokeTimesUs: keys
            )
        )
    }

    private static func buildUtterances(words: [Word], timeline: Timeline) -> [UtteranceSummary] {
        guard !words.isEmpty else { return [] }
        let cutRanges = timeline.segments.filter { $0.status == .cut }.map(\.range)

        var summaries: [UtteranceSummary] = []
        var bucket: [(index: Int, word: Word)] = []

        func flush() {
            guard let first = bucket.first, let last = bucket.last else { return }
            let startUs = first.word.startUs
            let endUs = last.word.endUs
            let midUs = startUs + (endUs - startUs) / 2
            let isCut = cutRanges.contains { $0.contains(midUs) }
            let outStart = SubtitleGenerator.mapSourceToOutputUs(startUs, timeline: timeline)
            let outEnd = SubtitleGenerator.mapSourceToOutputUs(max(startUs, endUs - 1), timeline: timeline)
            let text = bucket.map(\.word.text).joined()
            let avgConf = bucket.reduce(0.0) { $0 + $1.word.confidence } / Double(bucket.count)

            summaries.append(UtteranceSummary(
                id: String(format: "U%04d", summaries.count + 1),
                wordStartIndex: first.index,
                wordEndIndex: last.index,
                sourceStartUs: startUs,
                sourceEndUs: endUs,
                outputStartUs: outStart,
                outputEndUs: outEnd,
                text: text,
                averageConfidence: avgConf,
                isCut: isCut
            ))
            bucket.removeAll(keepingCapacity: true)
        }

        for (index, word) in words.enumerated() {
            if let prev = bucket.last, word.startUs - prev.word.endUs >= 700_000 {
                flush()
            }
            bucket.append((index, word))
            let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let ch = trimmed.last, utteranceEnders.contains(ch) {
                flush()
            }
        }
        flush()
        return summaries
    }

    private static func readIfExists(_ url: URL) -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else { return Data() }
        return (try? Data(contentsOf: url)) ?? Data()
    }

    private static func hexDigest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
