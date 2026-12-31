import Foundation

extension EditorModel {

    // MARK: - 撤销 / 重做（单一有序日志，内存与磁盘严格同步）

    func undo() {
        guard let record = undoJournal.last else { return }
        switch record {
        case .timelineDisk:
            guard let snapshotStore else { return }
            do {
                let restored = try snapshotStore.undo()
                _ = undoJournal.popLast()
                redoJournal.append(.timelineDisk)
                timeline = restored.timeline
                reloadTranscriptFromDiskIfPresent()
            } catch SnapshotError.nothingToUndo {
                _ = undoJournal.popLast()
                pipelineMessage = "已跳过空的撤销记录"
                return
            } catch {
                pipelineMessage = "撤销时间线失败：\(error.localizedDescription)"
                return
            }
        case .styleDisk(let before, let after):
            guard persistStyleToDisk(before) else { return }
            _ = undoJournal.popLast()
            redoJournal.append(.styleDisk(before: before, after: after))
            style = before
        case .transcriptDisk(let before, let after):
            guard persistTranscriptToDisk(before) else { return }
            _ = undoJournal.popLast()
            redoJournal.append(.transcriptDisk(before: before, after: after))
            setTranscriptSilently(before)
        case .memory(let snapshot):
            _ = undoJournal.popLast()
            redoJournal.append(.memory(Snapshot(timeline: timeline, style: style, transcript: transcript)))
            timeline = snapshot.timeline
            style = snapshot.style
            setTranscriptSilently(snapshot.transcript)
        }
        validationErrors = []
        onPlayheadOrStyleChanged?()
    }

    func redo() {
        guard let record = redoJournal.last else { return }
        switch record {
        case .timelineDisk:
            guard let snapshotStore else { return }
            do {
                let restored = try snapshotStore.redo()
                _ = redoJournal.popLast()
                undoJournal.append(.timelineDisk)
                timeline = restored.timeline
                reloadTranscriptFromDiskIfPresent()
            } catch {
                pipelineMessage = "重做时间线失败：\(error.localizedDescription)"
                return
            }
        case .styleDisk(let before, let after):
            guard persistStyleToDisk(after) else { return }
            _ = redoJournal.popLast()
            undoJournal.append(.styleDisk(before: before, after: after))
            style = after
        case .transcriptDisk(let before, let after):
            guard persistTranscriptToDisk(after) else { return }
            _ = redoJournal.popLast()
            undoJournal.append(.transcriptDisk(before: before, after: after))
            setTranscriptSilently(after)
        case .memory(let snapshot):
            _ = redoJournal.popLast()
            undoJournal.append(.memory(Snapshot(timeline: timeline, style: style, transcript: transcript)))
            timeline = snapshot.timeline
            style = snapshot.style
            setTranscriptSilently(snapshot.transcript)
        }
        validationErrors = []
        onPlayheadOrStyleChanged?()
    }

    // MARK: - 内部提交

    func applyEdit(timeline transform: (inout Timeline) -> Void) {
        var candidate = timeline
        transform(&candidate)
        commit(candidate, style: nil)
    }

    func applyEdit(style transform: (inout Style) -> Void) {
        var candidate = style
        transform(&candidate)
        commit(timeline, style: candidate)
    }

    func commit(_ candidateTimeline: Timeline, style candidateStyle: Style?) {
        let timelineChanged = candidateTimeline != timeline
        let styleChanged = candidateStyle != nil && candidateStyle != style
        guard timelineChanged || styleChanged else { return }

        let result = EDLValidator.validate(
            timeline: candidateTimeline,
            sourceDurationUs: project.sourceDurationUs
        )
        guard result.isValid else {
            validationErrors = result.errors
            return
        }

        if let snapshotStore {
            if timelineChanged {
                let beforeSnap = try? snapshotStore.listSnapshots().last?.lastPathComponent
                do {
                    _ = try snapshotStore.commit(candidateTimeline, sourceDurationUs: project.sourceDurationUs)
                } catch SnapshotError.validationFailed(let errs) {
                    validationErrors = errs
                    return
                } catch {
                    pipelineMessage = error.localizedDescription
                    return
                }
                let afterSnap = try? snapshotStore.listSnapshots().last?.lastPathComponent
                if afterSnap != beforeSnap {
                    undoJournal.append(.timelineDisk)
                    trimDiskJournalIfNeeded()
                }
                redoJournal.removeAll()
                timeline = candidateTimeline
            }
            if let newStyle = candidateStyle, newStyle != style {
                let previousStyle = style
                guard persistStyleToDisk(newStyle) else { return }
                undoJournal.append(.styleDisk(before: previousStyle, after: newStyle))
                redoJournal.removeAll()
                snapshotStore.clearRedoHistory()
                style = newStyle
            }
        } else {
            undoJournal.append(.memory(Snapshot(timeline: timeline, style: style, transcript: transcript)))
            redoJournal.removeAll()
            timeline = candidateTimeline
            if let newStyle = candidateStyle {
                style = newStyle
            }
        }
        validationErrors = []
        onPlayheadOrStyleChanged?()
    }

    func persistStyleToDisk(_ newStyle: Style) -> Bool {
        guard let package else { return true }
        var updatedProject = project
        updatedProject.style = newStyle
        do {
            try package.writeJSON(updatedProject, to: package.projectJSON)
            return true
        } catch {
            pipelineMessage = "保存样式失败：\(error.localizedDescription)"
            return false
        }
    }

    func persistTranscriptToDisk(_ newTranscript: Transcript) -> Bool {
        guard let package else { return true }
        do {
            try package.writeJSON(newTranscript, to: package.transcriptJSON)
            return true
        } catch {
            pipelineMessage = "保存文稿修改失败：\(error.localizedDescription)"
            return false
        }
    }

    private func reloadTranscriptFromDiskIfPresent() {
        guard let package, FileManager.default.fileExists(atPath: package.transcriptJSON.path) else {
            return
        }
        do {
            setTranscriptSilently(try package.loadTranscript())
        } catch {
            pipelineMessage = "重新加载文稿失败：\(error.localizedDescription)"
        }
    }

    func trimDiskJournalIfNeeded() {
        let limit = snapshotStore?.retentionCount ?? AppConstants.snapshotRetentionCount
        var diskCount = undoJournal.reduce(0) { $0 + ($1 == .timelineDisk ? 1 : 0) }
        while diskCount > limit, let firstDiskIdx = undoJournal.firstIndex(of: .timelineDisk) {
            undoJournal.remove(at: firstDiskIdx)
            diskCount -= 1
        }
    }

    func recordExternalTimelineCommit(_ updated: Timeline, snapshotCreated: Bool = true) {
        timeline = updated
        redoJournal.removeAll()
        snapshotStore?.clearRedoHistory()
        if snapshotStore != nil && snapshotCreated {
            undoJournal.append(.timelineDisk)
            trimDiskJournalIfNeeded()
        }
    }
}
