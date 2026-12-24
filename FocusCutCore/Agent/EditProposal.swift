import Foundation

/// 提案校验与原子提交引擎（双指纹乐观锁 + 风控护栏 + D5 快照 + D8 EDL 校验）。
public enum EditProposalEngine {

    /// 校验提案（严格只读，不修改磁盘上的任何文件）。
    public static func validate(
        _ proposal: EditProposal,
        package: ProjectPackage
    ) throws -> ProposalValidationReport {
        let eval = try evaluate(proposal, package: package, includeUncheckedReviewItems: true)
        return eval.report
    }

    /// 提交提案到 `derived/proposals/`，可选在通过护栏后直接原子应用。
    public static func submit(
        _ proposal: EditProposal,
        package: ProjectPackage,
        autoApply: Bool,
        applyUncheckedReviewItems: Bool = false
    ) throws -> ProposalSubmitReceipt {
        let fullEval = try evaluate(
            proposal,
            package: package,
            includeUncheckedReviewItems: applyUncheckedReviewItems
        )
        if !fullEval.report.fingerprintMatched {
            let live = try ProjectContextExporter.computeFingerprints(package: package)
            throw EditProposalError.fingerprintMismatch(
                expectedProject: proposal.projectFingerprint,
                actualProject: live.projectFingerprint,
                expectedContext: proposal.contextFingerprint,
                actualContext: live.contextFingerprint
            )
        }
        guard fullEval.report.ok else {
            throw EditProposalError.validationFailed(fullEval.report.errors)
        }

        let proposalId = proposal.proposalId ?? "prop_\(Int64(Date().timeIntervalSince1970 * 1_000))"
        var storedProposal = proposal
        storedProposal.proposalId = proposalId
        let outURL = package.proposalsDirectory.appendingPathComponent("\(proposalId).json")
        try package.writeJSON(storedProposal, to: outURL)

        let reviewCount = fullEval.report.reviews.filter(\.requiresReview).count
        var finalDurationUs: Int64?

        if autoApply {
            let project = try package.loadProject()
            if let timeline = fullEval.candidateTimeline {
                let store = TimelineSnapshotStore(package: package)
                _ = try store.commit(timeline, sourceDurationUs: project.sourceDurationUs)
                finalDurationUs = timeline.timelineDurationUs
            }
            if let transcript = fullEval.candidateTranscript, fullEval.hasTranscriptChanges {
                try package.writeJSON(transcript, to: package.transcriptJSON)
            }
            if let redactions = proposal.redactions {
                try package.saveRedactions(redactions)
            }
        }

        return ProposalSubmitReceipt(
            proposalId: proposalId,
            storedPath: outURL.path,
            applied: autoApply,
            requiresUserReviewCount: reviewCount,
            timelineDurationUs: finalDurationUs,
            warnings: fullEval.report.warnings
        )
    }

    private struct EvaluationResult {
        let report: ProposalValidationReport
        let candidateTimeline: Timeline?
        let candidateTranscript: Transcript?
        let hasTranscriptChanges: Bool
    }

    private static func evaluate(
        _ proposal: EditProposal,
        package: ProjectPackage,
        includeUncheckedReviewItems: Bool
    ) throws -> EvaluationResult {
        let project = try package.loadProject()
        let live = try ProjectContextExporter.computeFingerprints(package: package)
        var errors: [String] = []
        var warnings: [String] = []
        var reviews: [ProposalItemReview] = []

        if proposal.schemaVersion != AppConstants.schemaVersion {
            errors.append("不支持的 schemaVersion=\(proposal.schemaVersion)")
        }

        let fpMatched = proposal.projectFingerprint == live.projectFingerprint
            && proposal.contextFingerprint == live.contextFingerprint
        if !fpMatched {
            errors.append("双指纹不匹配（工程或上下文已变更）")
        }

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
                    layout: .macWithPip,
                    audioFadeUs: AppConstants.audioCrossfadeUs
                )
            ])
        }
        let transcript = FileManager.default.fileExists(atPath: package.transcriptJSON.path)
            ? try package.loadTranscript()
            : Transcript(language: "zh", model: "none", words: [])
        let events = FileManager.default.fileExists(atPath: package.mouseEventsJSONL.path)
            ? try package.loadMouseEvents()
            : []
        let activityTimes = events
            .filter { $0.type == .leftDown || $0.type == .keyDown || $0.type == .zoomBookmark }
            .map(\.tUs)

        var actions: [RoughCutAction] = []
        var rawTimeCuts: [(range: TimeRange, reason: String)] = []

        for (idx, cut) in proposal.cuts.enumerated() {
            var flags: [String] = []
            let resolvedRange: TimeRange?
            if let fromIdx = cut.fromWordIndex, let toIdx = cut.toWordIndex {
                guard fromIdx <= toIdx,
                      transcript.words.indices.contains(fromIdx),
                      transcript.words.indices.contains(toIdx) else {
                    errors.append("cuts[\(idx)] 词索引越界 [\(fromIdx), \(toIdx)]")
                    continue
                }
                resolvedRange = TimeRange(startUs: transcript.words[fromIdx].startUs, endUs: transcript.words[toIdx].endUs)
            } else if let s = cut.sourceStartUs, let e = cut.sourceEndUs {
                guard s >= 0, s < e, e <= project.sourceDurationUs else {
                    errors.append("cuts[\(idx)] 源时间越界 [\(s), \(e))")
                    continue
                }
                resolvedRange = TimeRange(startUs: s, endUs: e)
            } else {
                errors.append("cuts[\(idx)] 缺少词索引或源时间区间")
                continue
            }

            if let range = resolvedRange {
                if range.durationUs > AppConstants.proposalMaxAutoCutUs {
                    flags.append("long_cut_over_30s")
                }
                let pad = AppConstants.idleActivityPaddingUs
                let overlaps = activityTimes.contains { $0 >= range.startUs - pad && $0 <= range.endUs + pad }
                if overlaps && cut.screenActionRedundant != true {
                    flags.append("overlaps_screen_activity")
                }
            }
            if cut.confidence != "high" {
                flags.append("low_confidence")
            }

            let needsReview = !flags.isEmpty
            reviews.append(ProposalItemReview(
                index: idx,
                kind: "cut",
                defaultChecked: !needsReview,
                requiresReview: needsReview,
                flags: flags,
                reason: cut.reason
            ))
            if needsReview {
                warnings.append("cuts[\(idx)] 标记为待复核：\(flags.joined(separator: ","))")
            }

            if !needsReview || includeUncheckedReviewItems {
                if let fromIdx = cut.fromWordIndex, let toIdx = cut.toWordIndex {
                    actions.append(.cutWordRange(startIndex: fromIdx, endIndex: toIdx, reason: cut.reason))
                } else if let range = resolvedRange {
                    rawTimeCuts.append((range, cut.reason))
                }
            }
        }

        var hasTranscriptChanges = false
        for (idx, rep) in proposal.replacements.enumerated() {
            guard transcript.words.indices.contains(rep.wordIndex) else {
                errors.append("replacements[\(idx)] 词索引越界 \(rep.wordIndex)")
                continue
            }
            let actual = transcript.words[rep.wordIndex].text
            guard actual == rep.expectedText else {
                errors.append("replacements[\(idx)] expectedText 不匹配：期望 '\(rep.expectedText)'，实际 '\(actual)'")
                continue
            }
            guard !rep.replacementText.isEmpty else {
                errors.append("replacements[\(idx)] replacementText 不能为空")
                continue
            }
            actions.append(.replaceText(wordIndex: rep.wordIndex, corrected: rep.replacementText))
            hasTranscriptChanges = true
        }

        if let redactions = proposal.redactions {
            for (idx, region) in redactions.enumerated() where !region.isValid || region.sourceEndUs > project.sourceDurationUs {
                errors.append("redactions[\(idx)] 坐标或时间范围非法")
            }
        }

        guard errors.isEmpty else {
            return EvaluationResult(
                report: ProposalValidationReport(
                    ok: false,
                    fingerprintMatched: fpMatched,
                    errors: errors,
                    warnings: warnings,
                    reviews: reviews,
                    projectedDurationUs: nil,
                    projectedCutCount: 0
                ),
                candidateTimeline: nil,
                candidateTranscript: nil,
                hasTranscriptChanges: false
            )
        }

        var workingTimeline = baseTimeline
        if !rawTimeCuts.isEmpty {
            workingTimeline = mergeRawCuts(into: workingTimeline, cuts: rawTimeCuts, sourceDurationUs: project.sourceDurationUs)
        }
        var (candidateTimeline, candidateTranscript) = try RoughCutApplier.apply(
            RoughCutSuggestion(actions: actions, summary: proposal.summary),
            to: transcript,
            baseTimeline: workingTimeline,
            sourceDurationUs: project.sourceDurationUs
        )
        if let proposedZooms = proposal.zooms {
            candidateTimeline.zooms = proposedZooms
        }

        let edlCheck = EDLValidator.validate(timeline: candidateTimeline, sourceDurationUs: project.sourceDurationUs)
        if !edlCheck.isValid {
            errors.append(contentsOf: edlCheck.errors.map(\.description))
        }

        let report = ProposalValidationReport(
            ok: errors.isEmpty,
            fingerprintMatched: fpMatched,
            errors: errors,
            warnings: warnings,
            reviews: reviews,
            projectedDurationUs: candidateTimeline.timelineDurationUs,
            projectedCutCount: candidateTimeline.segments.filter { $0.status == .cut }.count
        )
        return EvaluationResult(
            report: report,
            candidateTimeline: candidateTimeline,
            candidateTranscript: candidateTranscript,
            hasTranscriptChanges: hasTranscriptChanges
        )
    }

    private static func mergeRawCuts(
        into timeline: Timeline,
        cuts: [(range: TimeRange, reason: String)],
        sourceDurationUs: Int64
    ) -> Timeline {
        var all = timeline.segments.filter { $0.status == .cut && $0.range.isOrdered }.map { ($0.range, $0.reason ?? "已删除") }
        all.append(contentsOf: cuts)
        let sorted = all.sorted { $0.0.startUs < $1.0.startUs }
        var merged: [(TimeRange, String)] = []
        for item in sorted where item.0.isOrdered {
            if let last = merged.last, item.0.startUs <= last.0.endUs {
                merged[merged.count - 1] = (TimeRange(startUs: last.0.startUs, endUs: max(last.0.endUs, item.0.endUs)), last.1)
            } else {
                merged.append(item)
            }
        }
        var segments: [Segment] = []
        var cursor: Int64 = 0
        var seq = 1
        for (range, reason) in merged {
            if range.startUs > cursor {
                segments.append(Segment(id: String(format: "seg_%04d", seq), sourceStartUs: cursor, sourceEndUs: range.startUs, status: .keep, layout: .macWithPip, audioFadeUs: AppConstants.audioCrossfadeUs))
                seq += 1
            }
            segments.append(Segment(id: String(format: "seg_%04d", seq), sourceStartUs: range.startUs, sourceEndUs: range.endUs, status: .cut, reason: reason))
            seq += 1
            cursor = range.endUs
        }
        if cursor < sourceDurationUs {
            segments.append(Segment(id: String(format: "seg_%04d", seq), sourceStartUs: cursor, sourceEndUs: sourceDurationUs, status: .keep, layout: .macWithPip, audioFadeUs: AppConstants.audioCrossfadeUs))
        }
        let keepRanges = segments.filter { $0.status == .keep }.map(\.range)
        return Timeline(segments: segments, zooms: timeline.zooms.filter { z in keepRanges.contains { $0.contains(z.range) } })
    }
}
