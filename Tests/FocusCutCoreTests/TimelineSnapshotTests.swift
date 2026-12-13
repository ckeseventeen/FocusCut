import Foundation
import Testing
@testable import FocusCutCore

/// 快照撤销与原始素材只读完整性测试（D4 / D5 / spec §4）。
@Suite("TimelineSnapshotTests")
struct TimelineSnapshotTests {

    private func makeTempPackage() throws -> ProjectPackage {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-snapshot-\(UUID().uuidString)")
        let package = ProjectPackage(root: root)
        try FileManager.default.createDirectory(at: package.mediaDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: package.dataDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: package.historyDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: package.derivedDirectory, withIntermediateDirectories: true)
        return package
    }

    @Test("spec §4: 连续改动 10 步后撤销 10 步，timeline.json 与初始逐字节一致")
    func undo10StepsIsByteIdentical() throws {
        let package = try makeTempPackage()
        defer { try? FileManager.default.removeItem(at: package.root) }

        let durationUs: Int64 = 20_000_000
        let initial = SampleSpec.timeline
        try package.writeJSON(initial, to: package.timelineJSON)
        let initialBytes = try Data(contentsOf: package.timelineJSON)

        let store = TimelineSnapshotStore(package: package)

        for step in 1...10 {
            var edited = try JSONDecoder().decode(Timeline.self, from: package.loadTimelineData())
            edited.zooms[0].scale = 1.2 + Double(step) * 0.1
            try store.commit(edited, sourceDurationUs: durationUs)
        }

        #expect(try store.listSnapshots().count == 10)
        let afterEditsBytes = try Data(contentsOf: package.timelineJSON)
        #expect(afterEditsBytes != initialBytes)

        for _ in 1...10 {
            try store.undo()
        }

        let restoredBytes = try Data(contentsOf: package.timelineJSON)
        #expect(restoredBytes == initialBytes)
        #expect(!store.canUndo)
        #expect(store.canRedo)

        try store.redo()
        #expect(try Data(contentsOf: package.timelineJSON) != initialBytes)
        try store.undo()
        #expect(try Data(contentsOf: package.timelineJSON) == initialBytes)
    }

    @Test("提交非法 EDL 被拒绝，磁盘文件与历史快照保持不变")
    func commitInvalidEDLPreservesOriginalFile() throws {
        let package = try makeTempPackage()
        defer { try? FileManager.default.removeItem(at: package.root) }

        let initial = SampleSpec.timeline
        try package.writeJSON(initial, to: package.timelineJSON)
        let beforeBytes = try Data(contentsOf: package.timelineJSON)

        let store = TimelineSnapshotStore(package: package)
        var broken = initial
        broken.segments[0].sourceEndUs = 999_999_999

        #expect(throws: SnapshotError.self) {
            try store.commit(broken, sourceDurationUs: SampleSpec.sourceDurationUs)
        }
        #expect(try Data(contentsOf: package.timelineJSON) == beforeBytes)
        #expect(try store.listSnapshots().isEmpty)
    }

    @Test("快照保留数量遵循上限并丢弃最旧记录")
    func snapshotRetentionCapsCount() throws {
        let package = try makeTempPackage()
        defer { try? FileManager.default.removeItem(at: package.root) }

        try package.writeJSON(SampleSpec.timeline, to: package.timelineJSON)
        let store = TimelineSnapshotStore(package: package, retentionCount: 4)

        for step in 1...7 {
            var edited = SampleSpec.timeline
            edited.zooms[0].scale = 1.1 + Double(step) * 0.1
            try store.commit(edited, sourceDurationUs: SampleSpec.sourceDurationUs)
        }

        #expect(try store.listSnapshots().count == 4)
    }

    @Test("MediaIntegrity: 记录并校验 media/ SHA-256，发现篡改立刻报错")
    func mediaIntegrityDetectsTampering() throws {
        let package = try makeTempPackage()
        defer { try? FileManager.default.removeItem(at: package.root) }

        let mediaFile = package.mediaDirectory.appendingPathComponent("mic.wav")
        try Data("original-pcm-payload".utf8).write(to: mediaFile)

        let manifest = try MediaIntegrity.recordChecksums(in: package)
        #expect(manifest["media/mic.wav"] != nil)
        try MediaIntegrity.verify(in: package)

        // 篡改一个字节
        try Data("tampered-pcm-payload".utf8).write(to: mediaFile)
        #expect(throws: MediaIntegrityError.self) {
            try MediaIntegrity.verify(in: package)
        }
    }
}
