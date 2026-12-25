import Foundation

/// 剪辑台内置「AI 提案审阅抽屉」状态模型（UI 层零底层音视频依赖）。
@MainActor
@Observable
final class ProposalReviewModel {

    struct PendingProposal: Identifiable, Equatable {
        let id: String
        let fileURL: URL
        let proposal: EditProposal
        let report: ProposalValidationReport
        var checkedCutIndices: Set<Int>
        var checkedReplacementIndices: Set<Int>
        var includeRedactions: Bool
        var includeZooms: Bool

        var totalCheckedCount: Int {
            checkedCutIndices.count
                + checkedReplacementIndices.count
                + (includeRedactions && !(proposal.redactions ?? []).isEmpty ? 1 : 0)
                + (includeZooms && !(proposal.zooms ?? []).isEmpty ? 1 : 0)
        }
    }

    private(set) var proposals: [PendingProposal] = []
    var selectedProposalID: String?
    private(set) var statusMessage: String?
    private(set) var isStatusError: Bool = false

    var onRefresh: (() -> Void)?
    var onImportProposalFile: (() -> Void)?
    var onJumpToTimeUs: ((Int64) -> Void)?
    var onApplyProposal: ((EditProposal, URL) -> Result<String, Error>)?

    var pendingCount: Int { proposals.count }

    var selectedProposal: PendingProposal? {
        if let id = selectedProposalID, let match = proposals.first(where: { $0.id == id }) {
            return match
        }
        return proposals.first
    }

    func replaceProposals(_ items: [PendingProposal]) {
        proposals = items
        if let current = selectedProposalID, !items.contains(where: { $0.id == current }) {
            selectedProposalID = items.first?.id
        } else if selectedProposalID == nil {
            selectedProposalID = items.first?.id
        }
    }

    func toggleCut(proposalID: String, index: Int) {
        guard let idx = proposals.firstIndex(where: { $0.id == proposalID }) else { return }
        if proposals[idx].checkedCutIndices.contains(index) {
            proposals[idx].checkedCutIndices.remove(index)
        } else {
            proposals[idx].checkedCutIndices.insert(index)
        }
    }

    func toggleReplacement(proposalID: String, index: Int) {
        guard let idx = proposals.firstIndex(where: { $0.id == proposalID }) else { return }
        if proposals[idx].checkedReplacementIndices.contains(index) {
            proposals[idx].checkedReplacementIndices.remove(index)
        } else {
            proposals[idx].checkedReplacementIndices.insert(index)
        }
    }

    func setIncludeRedactions(proposalID: String, included: Bool) {
        guard let idx = proposals.firstIndex(where: { $0.id == proposalID }) else { return }
        proposals[idx].includeRedactions = included
    }

    func setIncludeZooms(proposalID: String, included: Bool) {
        guard let idx = proposals.firstIndex(where: { $0.id == proposalID }) else { return }
        proposals[idx].includeZooms = included
    }

    /// 构造仅包含用户已勾选条目的过滤提案（纯逻辑，便于单元测试）。
    static func buildFilteredProposal(from pending: PendingProposal) -> EditProposal {
        let filteredCuts = pending.proposal.cuts.enumerated()
            .filter { pending.checkedCutIndices.contains($0.offset) }
            .map(\.element)
        let filteredReplacements = pending.proposal.replacements.enumerated()
            .filter { pending.checkedReplacementIndices.contains($0.offset) }
            .map(\.element)
        return EditProposal(
            schemaVersion: pending.proposal.schemaVersion,
            proposalId: pending.proposal.proposalId,
            projectFingerprint: pending.proposal.projectFingerprint,
            contextFingerprint: pending.proposal.contextFingerprint,
            summary: pending.proposal.summary,
            cuts: filteredCuts,
            replacements: filteredReplacements,
            zooms: pending.includeZooms ? pending.proposal.zooms : nil,
            redactions: pending.includeRedactions ? pending.proposal.redactions : nil
        )
    }

    func applySelected() {
        guard let pending = selectedProposal else { return }
        guard pending.totalCheckedCount > 0 else {
            isStatusError = true
            statusMessage = "请至少勾选一条提案内容后再应用"
            return
        }
        let filtered = Self.buildFilteredProposal(from: pending)
        guard let onApplyProposal else { return }
        switch onApplyProposal(filtered, pending.fileURL) {
        case .success(let message):
            isStatusError = false
            statusMessage = message
        case .failure(let error):
            isStatusError = true
            statusMessage = error.localizedDescription
        }
    }

    func clearStatus() {
        statusMessage = nil
        isStatusError = false
    }
}
