import Foundation
import AppKit
import UniformTypeIdentifiers

/// 剪辑台口头禅清理与 AI 提案审阅抽屉桥接。
@MainActor
extension AppRuntimeBridge {

    func runOfflineFillerCut() {
        if let pkg = editingPackage {
            do {
                let beforeSnap = latestSnapshotName(in: pkg)
                let report = try RoughCutService.runOfflineFillerCut(package: pkg)
                let decoded = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
                if decoded != editorModel.timeline {
                    let snapshotCreated = latestSnapshotName(in: pkg) != beforeSnap
                    editorModel.replaceTimelineFromDisk(decoded, snapshotCreated: snapshotCreated)
                }
                editorModel.reportPipelineError(report.summary)
            } catch {
                editorModel.reportPipelineError(error.localizedDescription)
            }
        } else {
            editorModel.applyFillerCutInMemory()
        }
    }

    func bindProposalReviewCallbacks() {
        proposalReviewModel.onRefresh = { [weak self] in
            self?.refreshPendingProposals()
        }
        proposalReviewModel.onImportProposalFile = { [weak self] in
            self?.importProposalJSONIntoCurrentProject()
        }
        proposalReviewModel.onJumpToTimeUs = { [weak self] sourceUs in
            guard let self else { return }
            self.editorModel.playheadUs = max(0, min(self.editorModel.project.sourceDurationUs, sourceUs))
            self.schedulePreviewRender()
        }
        proposalReviewModel.onApplyProposal = { [weak self] filtered, storedURL in
            guard let self else {
                return .failure(NSError(domain: "FocusCut.Proposal", code: 0, userInfo: [NSLocalizedDescriptionKey: "运行时未就绪"]))
            }
            return self.applyReviewedProposal(filtered, storedURL: storedURL)
        }
    }

    func refreshPendingProposals() {
        guard let pkg = editingPackage else {
            proposalReviewModel.replaceProposals([])
            return
        }
        let dir = pkg.proposalsDirectory
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            proposalReviewModel.replaceProposals([])
            return
        }

        let sorted = urls
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }

        var loaded: [ProposalReviewModel.PendingProposal] = []
        for url in sorted {
            guard let data = try? Data(contentsOf: url),
                  let proposal = try? JSONDecoder().decode(EditProposal.self, from: data),
                  let report = try? EditProposalEngine.validate(proposal, package: pkg) else {
                continue
            }
            var checkedCuts: Set<Int> = []
            for idx in proposal.cuts.indices {
                let review = report.reviews.first { $0.kind == "cut" && $0.index == idx }
                if review?.defaultChecked ?? true {
                    checkedCuts.insert(idx)
                }
            }
            let checkedReps = Set(proposal.replacements.indices)
            loaded.append(ProposalReviewModel.PendingProposal(
                id: proposal.proposalId ?? url.deletingPathExtension().lastPathComponent,
                fileURL: url,
                proposal: proposal,
                report: report,
                checkedCutIndices: checkedCuts,
                checkedReplacementIndices: checkedReps,
                includeRedactions: !(proposal.redactions ?? []).isEmpty,
                includeZooms: !(proposal.zooms ?? []).isEmpty
            ))
        }
        proposalReviewModel.replaceProposals(loaded)
    }

    private func importProposalJSONIntoCurrentProject() {
        guard let pkg = editingPackage else { return }
        let panel = NSOpenPanel()
        panel.title = "导入 AI 剪辑提案 JSON"
        panel.prompt = "导入"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let proposal = try JSONDecoder().decode(EditProposal.self, from: data)
            let receipt = try EditProposalEngine.submit(proposal, package: pkg, autoApply: false)
            refreshPendingProposals()
            proposalReviewModel.selectedProposalID = receipt.proposalId
        } catch {
            editorModel.reportPipelineError("导入提案失败：\(error.localizedDescription)")
        }
    }

    private func applyReviewedProposal(_ filtered: EditProposal, storedURL: URL) -> Result<String, Error> {
        guard let pkg = editingPackage else {
            return .failure(NSError(domain: "FocusCut.Proposal", code: 1, userInfo: [NSLocalizedDescriptionKey: "当前未打开真实工程"]))
        }
        do {
            let beforeSnap = latestSnapshotName(in: pkg)
            let receipt = try EditProposalEngine.submit(
                filtered,
                package: pkg,
                autoApply: true,
                applyUncheckedReviewItems: true
            )
            try? FileManager.default.removeItem(at: storedURL)
            if receipt.storedPath != storedURL.path {
                try? FileManager.default.removeItem(atPath: receipt.storedPath)
            }
            let timeline = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
            let snapshotCreated = latestSnapshotName(in: pkg) != beforeSnap
            if FileManager.default.fileExists(atPath: pkg.transcriptJSON.path),
               let updatedTranscript = try? pkg.loadTranscript() {
                editorModel.replaceTranscript(updatedTranscript)
            }
            editorModel.replaceTimelineFromDisk(timeline, snapshotCreated: snapshotCreated)
            refreshPendingProposals()
            return .success("已应用提案（\(receipt.proposalId)），预览与时间线已更新")
        } catch {
            return .failure(error)
        }
    }
}
