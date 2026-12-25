import Foundation
import FocusCutCore

extension Commands {

    // MARK: - context

    static func context(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let snapshot = try ProjectContextExporter.export(package: package)
        if let outPath = options.optional("out") {
            let url = URL(fileURLWithPath: outPath)
            try package.writeJSON(snapshot, to: url)
            Output.printStatus("已写出工程上下文：\(url.path)")
        }
        try Output.printJSON(snapshot)
        return 0
    }

    // MARK: - plan

    static func plan(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let filePath = try options.require("file")
        let data = try Data(contentsOf: URL(fileURLWithPath: filePath))
        let proposal = try JSONDecoder().decode(EditProposal.self, from: data)

        if options.has("submit") {
            do {
                let receipt = try EditProposalEngine.submit(
                    proposal,
                    package: package,
                    autoApply: options.has("apply") || options.has("apply-all"),
                    applyUncheckedReviewItems: options.has("apply-all")
                )
                try Output.printJSON(receipt)
                Output.printStatus("提案 \(receipt.proposalId) 已保存（applied=\(receipt.applied)，待复核=\(receipt.requiresUserReviewCount)）")
                return 0
            } catch EditProposalError.fingerprintMismatch {
                Output.printError("双指纹不匹配：工程已变化，请重新运行 context 获取最新指纹")
                return 4
            } catch let error as EditProposalError {
                Output.printError(error.localizedDescription)
                return 1
            }
        }

        let report = try EditProposalEngine.validate(proposal, package: package)
        try Output.printJSON(report)
        if !report.fingerprintMatched {
            Output.printStatus("提案指纹失配（退出码 4）")
            return 4
        }
        return report.ok ? 0 : 1
    }

    // MARK: - audit

    static func audit(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let report = try ProjectAuditor.audit(package: package)
        try Output.printJSON(report)
        Output.printStatus("体检结论：\(report.status)（错误=\(report.errorCount)，警告=\(report.warningCount)）")
        return report.errorCount > 0 ? 1 : 0
    }

    // MARK: - subtitles

    static func subtitles(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let project = try package.loadProject()
        let timeline = try loadTimeline(package: package, project: project)
        let transcript = try package.loadTranscript()
        let opts = SubtitleCleanupOptions(
            stripCertainFillers: options.has("clean"),
            dedupeStutterRepeats: options.has("clean")
        )
        let (cues, diagnostics) = SubtitleGenerator.generate(transcript: transcript, timeline: timeline, options: opts)

        if options.has("srt") {
            let srt = SubtitleGenerator.formatSRT(cues)
            if let outPath = options.optional("out") {
                try package.writeAtomically(Data(srt.utf8), to: URL(fileURLWithPath: outPath))
                Output.printStatus("已导出 SRT 字幕：\(outPath)（\(cues.count) 条）")
            } else {
                print(srt, terminator: "")
            }
            return 0
        }

        struct SubtitlePayload: Codable {
            let diagnostics: SubtitleDiagnosticSummary
            let cues: [SubtitleCue]
        }
        let payload = SubtitlePayload(diagnostics: diagnostics, cues: cues)
        if let outPath = options.optional("out") {
            try package.writeJSON(payload, to: URL(fileURLWithPath: outPath))
        }
        try Output.printJSON(payload)
        return 0
    }

    // MARK: - chapters

    static func chapters(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let project = try package.loadProject()
        let timeline = try loadTimeline(package: package, project: project)
        let transcript = try? package.loadTranscript()
        let script = try? package.loadScript()
        let telemetry = try? package.loadPrompterTelemetry()
        let list = ChapterGenerator.generate(
            timeline: timeline,
            transcript: transcript,
            script: script,
            telemetry: telemetry
        )
        let format = (options.optional("format") ?? "json").lowercased()
        if format == "youtube" {
            let text = ChapterGenerator.formatYouTubeTimestamps(list)
            if let outPath = options.optional("out") {
                try package.writeAtomically(Data(text.utf8), to: URL(fileURLWithPath: outPath))
            } else {
                print(text)
            }
            return 0
        }
        if let outPath = options.optional("out") {
            try package.writeJSON(list, to: URL(fileURLWithPath: outPath))
        }
        try Output.printJSON(list)
        return 0
    }

    // MARK: - idle

    static func idle(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let project = try package.loadProject()
        let baseTimeline = try loadTimeline(package: package, project: project)
        let events = FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path)
            ? try package.loadMouseEvents()
            : []
        let transcript = try? package.loadTranscript()
        let thresholdUs = Int64(options.optional("threshold-ms").flatMap(Int64.init) ?? (AppConstants.idleGapMinDurationUs / 1_000)) * 1_000
        let keepUs = Int64(options.optional("keep-ms").flatMap(Int64.init) ?? (AppConstants.idleGapKeepPaddingUs / 1_000)) * 1_000

        let (updatedTimeline, gaps) = IdleGapDetector.buildTimeline(
            sourceDurationUs: project.sourceDurationUs,
            baseTimeline: baseTimeline,
            mouseEvents: events,
            words: transcript?.words ?? [],
            silences: transcript?.silences ?? [],
            thresholdUs: thresholdUs,
            keepPaddingUs: keepUs
        )

        var applied = false
        if options.has("apply") && !gaps.isEmpty && updatedTimeline != baseTimeline {
            let store = TimelineSnapshotStore(package: package)
            _ = try store.commit(updatedTimeline, sourceDurationUs: project.sourceDurationUs)
            applied = true
        }

        struct IdleReport: Codable {
            let applied: Bool
            let gapCount: Int
            let totalSavedUs: Int64
            let gaps: [IdleGap]
        }
        let report = IdleReport(
            applied: applied,
            gapCount: gaps.count,
            totalSavedUs: gaps.reduce(Int64(0)) { $0 + $1.savedUs },
            gaps: gaps
        )
        try Output.printJSON(report)
        return 0
    }

    // MARK: - declare-click

    static func declareClick(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let project = try package.loadProject()
        guard let tMs = Int64(try options.require("t-ms")),
              let x = Double(try options.require("x")),
              let y = Double(try options.require("y")) else {
            Output.printError("t-ms / x / y 参数必须为合法数字")
            return 2
        }
        guard (0.0...1.0).contains(x), (0.0...1.0).contains(y) else {
            Output.printError("归一化坐标 x / y 必须在 [0.0, 1.0] 内")
            return 2
        }
        let rawType = options.optional("type") ?? MouseEventType.leftDown.rawValue
        guard let eventType = MouseEventType(rawValue: rawType) else {
            Output.printError("未知事件类型：\(rawType)")
            return 2
        }

        var events = FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path)
            ? try package.loadMouseEvents()
            : []
        let tUs = max(0, min(project.sourceDurationUs, tMs * 1_000))
        let newEvent = MouseEvent(
            tUs: tUs,
            type: eventType,
            x: x,
            y: y,
            keyCombo: options.optional("key-combo")
        )
        events.append(newEvent)
        events.sort { $0.tUs < $1.tUs }
        let jsonl = try MouseEventJSONL.encode(events)
        try package.writeAtomically(Data(jsonl.utf8), to: package.mouseEventsJSONL)

        var zoomCount: Int?
        if options.has("recluster") {
            var timeline = try loadTimeline(package: package, project: project)
            let keepRanges = timeline.segments.filter { $0.status == .keep }.map(\.range)
            timeline.zooms = ZoomClusterer.generateZooms(
                from: events,
                sourceDurationUs: project.sourceDurationUs,
                keepRanges: keepRanges,
                portraitAvoidance: ZoomClusterer.PortraitAvoidance.from(style: project.style),
                filterScrollClicks: true,
                minDurationUs: AppConstants.zoomMinEffectiveDurationUs
            )
            let store = TimelineSnapshotStore(package: package)
            _ = try store.commit(timeline, sourceDurationUs: project.sourceDurationUs)
            zoomCount = timeline.zooms.count
        }

        struct DeclareReceipt: Codable {
            let ok: Bool
            let eventCount: Int
            let recordedTUs: Int64
            let zoomCount: Int?
        }
        try Output.printJSON(DeclareReceipt(ok: true, eventCount: events.count, recordedTUs: tUs, zoomCount: zoomCount))
        return 0
    }

    static func loadTimeline(package: ProjectPackage, project: Project) throws -> Timeline {
        if FileManager.default.fileExists(atPath: package.timelineJSON.path) {
            return try JSONDecoder().decode(Timeline.self, from: package.loadTimelineData())
        }
        return Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: project.sourceDurationUs, status: .keep, layout: .macWithPip, audioFadeUs: AppConstants.audioCrossfadeUs)
        ])
    }
}
