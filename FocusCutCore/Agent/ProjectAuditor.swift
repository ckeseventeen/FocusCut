import Foundation

/// 体检问题严重级别。
public enum AuditSeverity: String, Codable, Equatable, Sendable {
    case info
    case warning
    case error
}

/// 单条工程体检发现。
public struct AuditFinding: Codable, Equatable, Sendable {
    public let code: String
    public let severity: AuditSeverity
    public let message: String
    public let timeUs: Int64?

    public init(code: String, severity: AuditSeverity, message: String, timeUs: Int64? = nil) {
        self.code = code
        self.severity = severity
        self.message = message
        self.timeUs = timeUs
    }
}

/// 只读工程体检报告（`focuscut-cli audit`）。
public struct ProjectAuditReport: Codable, Equatable, Sendable {
    public let status: String
    public let projectFingerprint: String
    public let sourceDurationUs: Int64
    public let timelineDurationUs: Int64
    public let errorCount: Int
    public let warningCount: Int
    public let findings: [AuditFinding]

    public init(
        status: String,
        projectFingerprint: String,
        sourceDurationUs: Int64,
        timelineDurationUs: Int64,
        errorCount: Int,
        warningCount: Int,
        findings: [AuditFinding]
    ) {
        self.status = status
        self.projectFingerprint = projectFingerprint
        self.sourceDurationUs = sourceDurationUs
        self.timelineDurationUs = timelineDurationUs
        self.errorCount = errorCount
        self.warningCount = warningCount
        self.findings = findings
    }
}

/// 只读工程健康检查器：媒体完整性、EDL、切点爆音、缩放节奏、打码与口头禅/空档残留。
public enum ProjectAuditor {

    public static func audit(package: ProjectPackage) throws -> ProjectAuditReport {
        let project = try package.loadProject()
        let fingerprints = try ProjectContextExporter.computeFingerprints(package: package)
        var findings: [AuditFinding] = []

        // 1. 媒体轨存在性检查。
        for track in project.tracks {
            let url = package.trackURL(track)
            if !FileManager.default.fileExists(atPath: url.path) {
                findings.append(AuditFinding(
                    code: "missing_media",
                    severity: .error,
                    message: "缺少声明的轨道文件：\(track.file)"
                ))
            }
        }

        // 2. EDL 校验。
        let timeline: Timeline
        if FileManager.default.fileExists(atPath: package.timelineJSON.path) {
            let data = try package.loadTimelineData()
            let edlResult = EDLValidator.validate(data: data, sourceDurationUs: project.sourceDurationUs)
            if !edlResult.isValid {
                for err in edlResult.errors {
                    findings.append(AuditFinding(
                        code: "edl_invalid",
                        severity: .error,
                        message: err.description
                    ))
                }
            }
            timeline = (try? JSONDecoder().decode(Timeline.self, from: data)) ?? Timeline()
        } else {
            findings.append(AuditFinding(
                code: "missing_timeline",
                severity: .warning,
                message: "缺少 data/timeline.json"
            ))
            timeline = Timeline()
        }

        // 3. 切点音频峰值跳变检查。
        if let mic = project.tracks.first(where: { $0.type == .microphone }),
           mic.file.lowercased().hasSuffix(".wav"),
           FileManager.default.fileExists(atPath: package.trackURL(mic).path),
           let wave = try? package.loadWave(for: mic) {
            let spliceReport = AudioMeasurement.measureSplices(
                timeline: timeline,
                wave: wave,
                startOffsetUs: mic.startOffsetUs
            )
            for cut in spliceReport.cuts where !cut.withinLimit {
                findings.append(AuditFinding(
                    code: "splice_audio_jump",
                    severity: .warning,
                    message: String(format: "切点跳变 %.1f dB 超过 %.1f dB 上限", cut.jumpDb, spliceReport.limitDb),
                    timeUs: cut.cutUs
                ))
            }
        }

        // 4. 缩放节奏检查。
        let sortedZooms = timeline.zooms.sorted { $0.sourceStartUs < $1.sourceStartUs }
        for (idx, zoom) in sortedZooms.enumerated() {
            if zoom.range.durationUs < AppConstants.zoomMinEffectiveDurationUs {
                findings.append(AuditFinding(
                    code: "zoom_too_short",
                    severity: .warning,
                    message: "缩放 \(zoom.id) 仅持续 \(zoom.range.durationUs / 1_000)ms，可能引起闪放",
                    timeUs: zoom.sourceStartUs
                ))
            }
            if zoom.scale > AppConstants.zoomAuditMaxRecommendedScale {
                findings.append(AuditFinding(
                    code: "zoom_scale_high",
                    severity: .warning,
                    message: String(format: "缩放 %@ 倍率 %.2f× 偏高（建议 ≤ %.1f×）", zoom.id, zoom.scale, AppConstants.zoomAuditMaxRecommendedScale),
                    timeUs: zoom.sourceStartUs
                ))
            }
            if idx > 0 {
                let prev = sortedZooms[idx - 1]
                let gapUs = zoom.sourceStartUs - prev.sourceEndUs
                let dist = hypot(zoom.targetPoint.x - prev.targetPoint.x, zoom.targetPoint.y - prev.targetPoint.y)
                if gapUs < 1_000_000 && dist > 0.45 {
                    findings.append(AuditFinding(
                        code: "zoom_rapid_whiplash",
                        severity: .warning,
                        message: "缩放 \(prev.id) → \(zoom.id) 跨屏跳跃过快（间隔 \(gapUs / 1_000)ms）",
                        timeUs: zoom.sourceStartUs
                    ))
                }
            }
        }

        // 5. 打码区域有效性检查。
        let redactions = try package.loadRedactions()
        for region in redactions {
            if !region.isValid || region.sourceEndUs > project.sourceDurationUs {
                findings.append(AuditFinding(
                    code: "invalid_redaction",
                    severity: .error,
                    message: "打码区域 \(region.id) 坐标或时间范围非法",
                    timeUs: region.sourceStartUs
                ))
            }
        }

        // 6. 口头禅与无操作空档残留提示。
        let events = FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path)
            ? (try? package.loadMouseEvents()) ?? []
            : []
        let transcript = FileManager.default.fileExists(atPath: package.transcriptJSON.path)
            ? try? package.loadTranscript()
            : nil
        if let transcript {
            let cutRanges = timeline.segments.filter { $0.status == .cut }.map(\.range)
            let certainFillers = FillerWordDetector.detect(in: transcript, mouseEvents: events).filter { filler in
                (filler.category == .certain || filler.category == .stutterRepeat)
                    && !cutRanges.contains { $0.contains(filler.startUs) }
            }
            if !certainFillers.isEmpty {
                findings.append(AuditFinding(
                    code: "residual_fillers",
                    severity: .info,
                    message: "保留段内仍有 \(certainFillers.count) 处可清理的明确口头禅/口吃重复"
                ))
            }
            let idleGaps = IdleGapDetector.detect(
                sourceDurationUs: project.sourceDurationUs,
                mouseEvents: events,
                words: transcript.words
            ).filter { gap in
                !cutRanges.contains { $0.contains(gap.cutStartUs) }
            }
            if !idleGaps.isEmpty {
                findings.append(AuditFinding(
                    code: "residual_idle_gaps",
                    severity: .info,
                    message: "检测到 \(idleGaps.count) 处无操作长空档可进一步收紧"
                ))
            }
        }

        let errorCount = findings.filter { $0.severity == .error }.count
        let warningCount = findings.filter { $0.severity == .warning }.count
        let status = errorCount > 0 ? "fail" : (warningCount > 0 ? "warn" : "pass")

        return ProjectAuditReport(
            status: status,
            projectFingerprint: fingerprints.projectFingerprint,
            sourceDurationUs: project.sourceDurationUs,
            timelineDurationUs: timeline.timelineDurationUs,
            errorCount: errorCount,
            warningCount: warningCount,
            findings: findings
        )
    }
}
