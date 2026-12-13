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

    public let package: ProjectPackage
    public let retentionCount: Int
    private let stateLock: OSAllocatedUnfairLock<[Data]>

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

    /// 校验并提交新的 `Timeline`：通过后保留旧文件字节快照并原子更新 `timeline.json`。
    @discardableResult
    public func commit(_ candidate: Timeline, sourceDurationUs: Int64) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(candidate)

        let validation = EDLValidator.validate(data: encoded, sourceDurationUs: sourceDurationUs)
        guard validation.isValid else {
            throw SnapshotError.validationFailed(validation.errors)
        }

        return try stateLock.withLock { redoStack in
            let manager = FileManager.default
            var createdSnapshot: URL?
            if manager.fileExists(atPath: package.timelineJSON.path) {
                let previousBytes = try Data(contentsOf: package.timelineJSON)
                createdSnapshot = try writeHistorySnapshotUnlocked(previousBytes)
            }

            do {
                try package.writeAtomically(encoded, to: package.timelineJSON)
            } catch {
                if let createdSnapshot {
                    try? manager.removeItem(at: createdSnapshot)
                }
                throw error
            }

            if createdSnapshot != nil {
                try pruneSnapshotsUnlocked()
            }
            redoStack.removeAll()
            return encoded
        }
    }

    /// 撤销一步，原子恢复上一个历史快照的原始字节并返回还原后的字节与模型。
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

            try package.writeAtomically(restoredBytes, to: package.timelineJSON)
            try manager.removeItem(at: latest)
            redoStack.append(currentBytes)
            return (restoredBytes, decoded)
        }
    }

    /// 重做一步，先解码校验再落盘，确保失败时不丢重做项且不留重复快照。
    @discardableResult
    public func redo() throws -> (data: Data, timeline: Timeline) {
        try stateLock.withLock { redoStack in
            guard let nextBytes = redoStack.last else {
                throw SnapshotError.nothingToRedo
            }

            // 先解码确认快照合法，再动磁盘和重做栈。
            let decoded = try JSONDecoder().decode(Timeline.self, from: nextBytes)

            let manager = FileManager.default
            var createdSnapshot: URL?
            if manager.fileExists(atPath: package.timelineJSON.path) {
                let currentBytes = try Data(contentsOf: package.timelineJSON)
                createdSnapshot = try writeHistorySnapshotUnlocked(currentBytes)
            }

            do {
                try package.writeAtomically(nextBytes, to: package.timelineJSON)
            } catch {
                if let createdSnapshot {
                    try? manager.removeItem(at: createdSnapshot)
                }
                throw error
            }

            if createdSnapshot != nil {
                try pruneSnapshotsUnlocked()
            }
            _ = redoStack.popLast()
            return (nextBytes, decoded)
        }
    }

    // MARK: - 私有（调用方已持有 stateLock）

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

    private func pruneSnapshotsUnlocked() throws {
        let manager = FileManager.default
        let updated = try listSnapshotsUnlocked()
        if updated.count > retentionCount {
            let overflow = updated.count - retentionCount
            for stale in updated.prefix(overflow) {
                try manager.removeItem(at: stale)
            }
        }
    }

    private static func parseSequence(_ filename: String) -> Int? {
        guard let prefix = filename.split(separator: "_").first else { return nil }
        return Int(prefix)
    }
}
