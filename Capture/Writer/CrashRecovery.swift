import Foundation
import AVFoundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 异常中断工程的恢复结果报告。
public struct CrashRecoveryReport: Codable, Equatable, Sendable {
    public let previousState: ProjectState
    public let recoveredDurationUs: Int64
    public let validMouseEventCount: Int
    public let droppedCorruptedLines: Int
    public let availableTrackIDs: [String]

    public init(
        previousState: ProjectState,
        recoveredDurationUs: Int64,
        validMouseEventCount: Int,
        droppedCorruptedLines: Int,
        availableTrackIDs: [String]
    ) {
        self.previousState = previousState
        self.recoveredDurationUs = recoveredDurationUs
        self.validMouseEventCount = validMouseEventCount
        self.droppedCorruptedLines = droppedCorruptedLines
        self.availableTrackIDs = availableTrackIDs
    }
}

/// 录制崩溃恢复（D6 + spec §4：异常中断后补齐元信息、修复 WAV 头、清洗 JSONL、生成有效 EDL）。
public enum CrashRecovery {

    public enum RecoveryError: Error, Sendable {
        case noRecoverableMedia
    }

    /// 检查并恢复一个未正常收尾（`state != .ready`）的 `.focuscut` 工程包。
    public static func recoverIfNeeded(package: ProjectPackage) async throws -> CrashRecoveryReport? {
        var project = try package.loadProject()
        guard project.state != .ready else { return nil }
        let previousState = project.state

        // 1. 修复可能未回填头部的 WAV 文件（例如进程被 kill -9 强杀）。
        for track in project.tracks where track.file.lowercased().hasSuffix(".wav") {
            let url = package.trackURL(track)
            if FileManager.default.fileExists(atPath: url.path) {
                try StreamingWaveWriter.repairHeaderIfNeeded(at: url)
            }
        }

        // 2. 逐轨验证磁盘上真实存在且可解码读取的轨道，测量真实媒体时长（剔除 0 字节或无 moov 的残缺 .mov）。
        var availableTracks: [Track] = []
        var measuredDurationUs: Int64 = 0
        for track in project.tracks {
            if let durationUs = await measureSingleTrackDurationUs(in: package, track: track), durationUs > 0 {
                availableTracks.append(track)
                measuredDurationUs = max(measuredDurationUs, durationUs + max(0, track.startOffsetUs))
            }
        }
        guard !availableTracks.isEmpty, measuredDurationUs > 0 else {
            throw RecoveryError.noRecoverableMedia
        }
        project.tracks = availableTracks
        project.sourceDurationUs = measuredDurationUs

        // 3. 清洗 append-only mouse_events.jsonl 末尾可能存在的半行残缺 JSON。
        let (validEvents, droppedLines) = try sanitizeMouseEvents(in: package)

        // 4. 若缺失或损坏 timeline.json，按实测时长与恢复的点击事件重建合法 EDL。
        let needsTimelineRebuild: Bool
        if FileManager.default.fileExists(atPath: package.timelineJSON.path),
           let raw = try? package.loadTimelineData(),
           EDLValidator.validate(data: raw, sourceDurationUs: measuredDurationUs).isValid {
            needsTimelineRebuild = false
        } else {
            needsTimelineRebuild = true
        }

        if needsTimelineRebuild {
            let hasIOSOnly = availableTracks.contains { $0.type == .iosScreen }
                && !availableTracks.contains { $0.type == .macScreen }
            let seg = Segment(
                id: "seg_0001",
                sourceStartUs: 0,
                sourceEndUs: measuredDurationUs,
                status: .keep,
                reason: "崩溃恢复完整片段",
                layout: hasIOSOnly ? .iosShowcase : .macWithPip,
                audioFadeUs: AppConstants.audioCrossfadeUs
            )
            let zooms = ZoomClusterer.generateZooms(
                from: validEvents,
                sourceDurationUs: measuredDurationUs,
                keepRanges: [seg.range]
            )
            let timeline = Timeline(
                schemaVersion: AppConstants.schemaVersion,
                segments: [seg],
                zooms: zooms
            )
            let store = TimelineSnapshotStore(package: package)
            try store.commit(timeline, sourceDurationUs: measuredDurationUs)
        }

        // 5. 生成只读完整性清单，将 state 推进到 ready。
        _ = try MediaIntegrity.recordChecksums(in: package)
        project.state = .ready
        try package.writeJSON(project, to: package.projectJSON)

        return CrashRecoveryReport(
            previousState: previousState,
            recoveredDurationUs: measuredDurationUs,
            validMouseEventCount: validEvents.count,
            droppedCorruptedLines: droppedLines,
            availableTrackIDs: availableTracks.map(\.id)
        )
    }

    /// 测量多路媒体文件中最长有效时长（微秒）。
    public static func measureMediaDurationUs(in package: ProjectPackage, tracks: [Track]) async -> Int64 {
        var maxDurationUs: Int64 = 0
        for track in tracks {
            if let us = await measureSingleTrackDurationUs(in: package, track: track) {
                maxDurationUs = max(maxDurationUs, us + max(0, track.startOffsetUs))
            }
        }
        return maxDurationUs
    }

    private static func measureSingleTrackDurationUs(in package: ProjectPackage, track: Track) async -> Int64? {
        let url = package.trackURL(track)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if track.file.lowercased().hasSuffix(".wav") {
            guard let wave = try? package.loadWave(for: track), wave.frameCount > 0 else { return nil }
            return wave.durationUs
        }
        let asset = AVURLAsset(url: url)
        guard let mediaTracks = try? await asset.load(.tracks), !mediaTracks.isEmpty,
              let duration = try? await asset.load(.duration) else {
            return nil
        }
        let us = CaptureClock.microseconds(from: duration)
        return us > 0 ? us : nil
    }

    /// 按字节按行清洗 append-only mouse_events.jsonl，兼容被崩溃截断的半个多字节 UTF-8 字符。
    static func sanitizeMouseEvents(in package: ProjectPackage) throws -> ([MouseEvent], Int) {
        let url = package.mouseEventsJSONL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ([], 0)
        }
        let rawData = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        var valid: [MouseEvent] = []
        var dropped = 0

        for lineSlice in rawData.split(separator: 0x0A, omittingEmptySubsequences: true) {
            var lineBytes = Array(lineSlice)
            while let first = lineBytes.first, first == 0x20 || first == 0x09 || first == 0x0D {
                lineBytes.removeFirst()
            }
            while let last = lineBytes.last, last == 0x20 || last == 0x09 || last == 0x0D {
                lineBytes.removeLast()
            }
            if lineBytes.isEmpty { continue }
            if let event = try? decoder.decode(MouseEvent.self, from: Data(lineBytes)) {
                valid.append(event)
            } else {
                dropped += 1
            }
        }

        if dropped > 0 {
            let cleaned = try MouseEventJSONL.encode(valid)
            try package.writeAtomically(Data(cleaned.utf8), to: url)
        }
        return (valid, dropped)
    }
}
