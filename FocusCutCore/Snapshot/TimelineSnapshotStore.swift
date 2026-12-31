import Foundation
import os

/// 落盘快照与撤销错误。
public enum SnapshotError: Error, Equatable, Sendable {
    case validationFailed([EDLValidationError])
    case nothingToUndo
    case nothingToRedo
    case missingTimelineFile
}

/// 基于 `timeline.history/` 的原子快照与撤销栈（D5 + D8）。
///
/// - 每次修改 `timeline.json` 前强制走 `EDLValidator`；不通过则绝不落盘、原文件字节不变。
/// - 每次通过后先把修改前的 `timeline.json` 原始字节存盘到 `timeline.history/`，再原子替换 `timeline.json`。
/// - `undo()` 按原始字节还原磁盘文件，保证多次改动后逐步撤销与初始状态逐字节一致。
public final class TimelineSnapshotStore: Sendable {

    private struct RedoEntry: Sendable {
        let timelineBytes: Data
        let transcriptBytes: Data?
    }

    private static let logger = Logger(subsystem: "local.focuscut.core", category: "TimelineSnapshotStore")

    public let package: ProjectPackage
    public let retentionCount: Int
    private let stateLock: OSAllocatedUnfairLock<[RedoEntry]>

    public init(
        package: ProjectPackage,
        retentionCount: Int = AppConstants.snapshotRetentionCount
    ) {
        self.package = package
        self.retentionCount = max(1, retentionCount)
        self.stateLock = OSAllocatedUnfairLock(initialState: [])
    }

    /// 返回当前磁盘 `timeline.history/` 中的快照文件（按文件名升序排列）。
    public func listSnapshots() throws -> [URL] {
        try stateLock.withLock { _ in
            try listSnapshotsUnlocked()
        }
    }

    public var canUndo: Bool {
        stateLock.withLock { _ in
            (try? listSnapshotsUnlocked().isEmpty == false) ?? false
        }
    }

    public var canRedo: Bool {
        stateLock.withLock { !$0.isEmpty }
    }

    /// 清空内存中的重做栈（供外部时间线/样式/文稿提交后保持跨栈一致性）。
    public func clearRedoHistory() {
        stateLock.withLock { $0.removeAll() }
    }

    /// 校验并提交新的 `Timeline`（可选同时快照并原子写入 `Transcript`）；不通过则绝不落盘。
    @discardableResult
    public func commit(
        _ candidate: Timeline,
        sourceDurationUs: Int64,
        transcript: Transcript? = nil
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(candidate)
        let encodedTranscript = try transcript.map { try encoder.encode($0) }

        let validation = EDLValidator.validate(data: encoded, sourceDurationUs: sourceDurationUs)
        guard validation.isValid else {
            throw SnapshotError.validationFailed(validation.errors)
        }

        return try stateLock.withLock { redoStack in
            let manager = FileManager.default
            var createdSnapshot: URL?
            var createdSidecar: URL?
            let previousTimelineBytes: Data?
            if manager.fileExists(atPath: package.timelineJSON.path) {
                let existing = try Data(contentsOf: package.timelineJSON)
                previousTimelineBytes = existing
                createdSnapshot = try writeHistorySnapshotUnlocked(existing)
            } else {
                previousTimelineBytes = nil
            }

            if encodedTranscript != nil, let createdSnapshot, manager.fileExists(atPath: package.transcriptJSON.path) {
                let previousTranscriptBytes = try Data(contentsOf: package.transcriptJSON)
                let sidecar = Self.transcriptSidecarURL(for: createdSnapshot)
                do {
                    try package.writeAtomically(previousTranscriptBytes, to: sidecar)
                    createdSidecar = sidecar
                } catch {
                    try? manager.removeItem(at: createdSnapshot)
                    throw error
                }
            }

            do {
                try package.writeAtomically(encoded, to: package.timelineJSON)
            } catch {
                if let createdSidecar { try? manager.removeItem(at: createdSidecar) }
                if let createdSnapshot { try? manager.removeItem(at: createdSnapshot) }
                throw error
            }

            if let encodedTranscript {
                do {
                    try package.writeAtomically(encodedTranscript, to: package.transcriptJSON)
                } catch {
                    if let previousTimelineBytes {
                        try? package.writeAtomically(previousTimelineBytes, to: package.timelineJSON)
                    }
                    if let createdSidecar { try? manager.removeItem(at: createdSidecar) }
                    if let createdSnapshot { try? manager.removeItem(at: createdSnapshot) }
                    throw error
                }
            }

            redoStack.removeAll()
            if createdSnapshot != nil {
                pruneSnapshotsBestEffortUnlocked()
            }
            return encoded
        }
    }

    /// 撤销一步，原子恢复上一个历史快照的原始字节（若存在配套文稿快照则预校验后一并还原）。
    @discardableResult
    public func undo() throws -> (data: Data, timeline: Timeline) {
        try stateLock.withLock { redoStack in
            let snapshots = try listSnapshotsUnlocked()
            guard let latest = snapshots.last else {
                throw SnapshotError.nothingToUndo
            }

            let manager = FileManager.default
            guard manager.fileExists(atPath: package.timelineJSON.path) else {
                throw SnapshotError.missingTimelineFile
            }

            let currentBytes = try Data(contentsOf: package.timelineJSON)
            let restoredBytes = try Data(contentsOf: latest)
            let decoded = try JSONDecoder().decode(Timeline.self, from: restoredBytes)

            let sidecar = Self.transcriptSidecarURL(for: latest)
            var currentTranscriptBytes: Data?
            var restoredTranscriptBytes: Data?
            if manager.fileExists(atPath: sidecar.path) {
                let sidecarBytes = try Data(contentsOf: sidecar)
                // 写入磁盘前预校验 sidecar，避免破坏已恢复的 timeline.json。
                _ = try JSONDecoder().decode(Transcript.self, from: sidecarBytes)
                restoredTranscriptBytes = sidecarBytes
                if manager.fileExists(atPath: package.transcriptJSON.path) {
                    currentTranscriptBytes = try Data(contentsOf: package.transcriptJSON)
                }
            }

            try package.writeAtomically(restoredBytes, to: package.timelineJSON)
            if let restoredTranscriptBytes {
                do {
                    try package.writeAtomically(restoredTranscriptBytes, to: package.transcriptJSON)
                } catch {
                    try? package.writeAtomically(currentBytes, to: package.timelineJSON)
                    throw error
                }
            }
            try manager.removeItem(at: latest)
            if restoredTranscriptBytes != nil {
                try? manager.removeItem(at: sidecar)
            }
            redoStack.append(RedoEntry(timelineBytes: currentBytes, transcriptBytes: currentTranscriptBytes))
            return (restoredBytes, decoded)
        }
    }

    /// 重做一步，先解码校验时间线与配套文稿再落盘。
    @discardableResult
    public func redo() throws -> (data: Data, timeline: Timeline) {
        try stateLock.withLock { redoStack in
            guard let entry = redoStack.last else {
                throw SnapshotError.nothingToRedo
            }

            // 先解码确认快照与配套文稿均合法，再动磁盘和重做栈。
            let decoded = try JSONDecoder().decode(Timeline.self, from: entry.timelineBytes)
            if let nextTranscriptBytes = entry.transcriptBytes {
                _ = try JSONDecoder().decode(Transcript.self, from: nextTranscriptBytes)
            }

            let manager = FileManager.default
            var createdSnapshot: URL?
            var createdSidecar: URL?
            let previousTimelineBytes: Data?
            if manager.fileExists(atPath: package.timelineJSON.path) {
                let currentBytes = try Data(contentsOf: package.timelineJSON)
                previousTimelineBytes = currentBytes
                createdSnapshot = try writeHistorySnapshotUnlocked(currentBytes)
            } else {
                previousTimelineBytes = nil
            }

            if entry.transcriptBytes != nil,
               let createdSnapshot,
               manager.fileExists(atPath: package.transcriptJSON.path) {
                let currentTranscript = try Data(contentsOf: package.transcriptJSON)
                let sidecar = Self.transcriptSidecarURL(for: createdSnapshot)
                do {
                    try package.writeAtomically(currentTranscript, to: sidecar)
                    createdSidecar = sidecar
                } catch {
                    try? manager.removeItem(at: createdSnapshot)
                    throw error
                }
            }

            do {
                try package.writeAtomically(entry.timelineBytes, to: package.timelineJSON)
            } catch {
                if let createdSidecar { try? manager.removeItem(at: createdSidecar) }
                if let createdSnapshot { try? manager.removeItem(at: createdSnapshot) }
                throw error
            }

            if let nextTranscriptBytes = entry.transcriptBytes {
                do {
                    try package.writeAtomically(nextTranscriptBytes, to: package.transcriptJSON)
                } catch {
                    if let previousTimelineBytes {
                        try? package.writeAtomically(previousTimelineBytes, to: package.timelineJSON)
                    }
                    if let createdSidecar { try? manager.removeItem(at: createdSidecar) }
                    if let createdSnapshot { try? manager.removeItem(at: createdSnapshot) }
                    throw error
                }
            }

            _ = redoStack.popLast()
            if createdSnapshot != nil {
                pruneSnapshotsBestEffortUnlocked()
            }
            return (entry.timelineBytes, decoded)
        }
    }

    // MARK: - 私有（调用方已持有 stateLock）

    private static func transcriptSidecarURL(for snapshotURL: URL) -> URL {
        snapshotURL.deletingPathExtension().appendingPathExtension("transcript")
    }

    private func listSnapshotsUnlocked() throws -> [URL] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: package.historyDirectory.path) else {
            return []
        }
        let items = try manager.contentsOfDirectory(
            at: package.historyDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return items
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func writeHistorySnapshotUnlocked(_ bytes: Data) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: package.historyDirectory, withIntermediateDirectories: true)

        let existing = try listSnapshotsUnlocked()
        let nextSeq = (existing.last.flatMap { Self.parseSequence($0.lastPathComponent) } ?? 0) + 1
        let timestampMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let filename = String(format: "%06d_%lld.json", nextSeq, timestampMs)
        let destination = package.historyDirectory.appendingPathComponent(filename)

        try package.writeAtomically(bytes, to: destination)
        return destination
    }

    private func pruneSnapshotsBestEffortUnlocked() {
        do {
            let manager = FileManager.default
            let updated = try listSnapshotsUnlocked()
            if updated.count > retentionCount {
                let overflow = updated.count - retentionCount
                for stale in updated.prefix(overflow) {
                    try manager.removeItem(at: stale)
                    try? manager.removeItem(at: Self.transcriptSidecarURL(for: stale))
                }
            }
        } catch {
            Self.logger.warning("清理历史快照失败（不影响已提交的编辑）：\(error.localizedDescription, privacy: .public)")
        }
    }

    private static func parseSequence(_ filename: String) -> Int? {
        guard let prefix = filename.split(separator: "_").first else { return nil }
        return Int(prefix)
    }
}
