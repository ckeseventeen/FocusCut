import Foundation
import Testing
@testable import FocusCut

@Suite("AI 提案审阅抽屉与 3:4 竖版导出模型测试")
struct ProposalReviewAndExportTests {

    @Test("ProposalReviewModel 仅保留用户勾选的删减/改字与打码开关")
    @MainActor
    func filterCheckedProposalItems() {
        let proposal = EditProposal(
            proposalId: "prop_01",
            projectFingerprint: "fp_proj",
            contextFingerprint: "fp_ctx",
            summary: "清理口头禅与隐私打码",
            cuts: [
                ProposedCut(sourceStartUs: 1_000_000, sourceEndUs: 2_000_000, category: "filler", reason: "低风险口头禅"),
                ProposedCut(sourceStartUs: 5_000_000, sourceEndUs: 40_000_000, category: "abandoned_take", reason: "超长删减需复核")
            ],
            replacements: [
                ProposedTextReplacement(wordIndex: 0, expectedText: "cloud", replacementText: "Claude", reason: "术语修正")
            ],
            redactions: [
                RedactionRegion(id: "r1", sourceStartUs: 0, sourceEndUs: 3_000_000, x: 0.1, y: 0.1, width: 0.2, height: 0.05)
            ]
        )
        let report = ProposalValidationReport(
            ok: true,
            fingerprintMatched: true,
            errors: [],
            warnings: [],
            reviews: [
                ProposalItemReview(index: 0, kind: "cut", defaultChecked: true, requiresReview: false, flags: [], reason: "ok"),
                ProposalItemReview(index: 1, kind: "cut", defaultChecked: false, requiresReview: true, flags: ["long_cut_30s"], reason: "long")
            ],
            projectedDurationUs: 10_000_000,
            projectedCutCount: 2
        )
        let pending = ProposalReviewModel.PendingProposal(
            id: "prop_01",
            fileURL: URL(fileURLWithPath: "/tmp/prop_01.json"),
            proposal: proposal,
            report: report,
            checkedCutIndices: [0],
            checkedReplacementIndices: [0],
            includeRedactions: true,
            includeZooms: false
        )

        let model = ProposalReviewModel()
        model.replaceProposals([pending])
        #expect(model.pendingCount == 1)

        let filtered = ProposalReviewModel.buildFilteredProposal(from: pending)
        #expect(filtered.cuts.count == 1)
        #expect(filtered.cuts[0].reason == "低风险口头禅")
        #expect(filtered.replacements.count == 1)
        #expect(filtered.redactions?.count == 1)

        model.setIncludeRedactions(proposalID: "prop_01", included: false)
        let withoutRedactions = ProposalReviewModel.buildFilteredProposal(from: model.selectedProposal!)
        #expect(withoutRedactions.redactions == nil)
    }

    @Test("ExportModel 支持 3:4 竖版导出规格与体积估算")
    @MainActor
    func exportModelVertical3x4Spec() {
        let model = ExportModel(timelineDurationUs: 60_000_000)
        model.spec = .vertical3x4
        #expect(model.spec.fileExtension == "mp4")
        #expect(model.supportsAudioLoudness)
        #expect(model.estimatedBytes > 0)
    }
}
