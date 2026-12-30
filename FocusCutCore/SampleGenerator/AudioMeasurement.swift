import Foundation

/// 各轨时间偏移的测量结果。
public struct SyncMeasurement: Codable, Equatable, Sendable {

    /// 轨道 id。
    public let trackId: String

    /// 轨道类型。
    public let trackType: TrackType

    /// 音频文件相对工程包根目录的路径。
    public let file: String

    /// `project.json` 里声明的偏移（微秒）。
    public let declaredOffsetUs: Int64

    /// 从音频文件实测的偏移（微秒）。测不出来时为 nil。
    public let measuredOffsetUs: Int64?

    /// 实测值与声明值的误差（微秒）。测不出来时为 nil。
    public let deltaUs: Int64?

    /// 误差是否在容差内。
    public let withinTolerance: Bool

    public init(
        trackId: String,
        trackType: TrackType,
        file: String,
        declaredOffsetUs: Int64,
        measuredOffsetUs: Int64?,
        toleranceUs: Int64
    ) {
        self.trackId = trackId
        self.trackType = trackType
        self.file = file
        self.declaredOffsetUs = declaredOffsetUs
        self.measuredOffsetUs = measuredOffsetUs
        if let measured = measuredOffsetUs {
            self.deltaUs = measured - declaredOffsetUs
            self.withinTolerance = abs(measured - declaredOffsetUs) <= toleranceUs
        } else {
            self.deltaUs = nil
            self.withinTolerance = false
        }
    }
}

/// 偏移测量的汇总。
public struct SyncReport: Codable, Equatable, Sendable {
    /// 各轨测量结果。
    public let tracks: [SyncMeasurement]
    /// 判定用的容差（微秒）。
    public let toleranceUs: Int64
    /// 是否有任何一轨超出容差或测不出来。
    public var hasFailure: Bool {
        tracks.contains { !$0.withinTolerance }
    }

    public init(tracks: [SyncMeasurement], toleranceUs: Int64) {
        self.tracks = tracks
        self.toleranceUs = toleranceUs
    }
}

/// 一个切点的峰值跳变测量。
public struct CutMeasurement: Codable, Equatable, Sendable {

    /// 切点位置（源时间，微秒）。
    public let cutUs: Int64

    /// 切点前窗口内的峰值（dBFS）。
    public let peakBeforeDbfs: Double

    /// 切点后窗口内的峰值（dBFS）。
    public let peakAfterDbfs: Double

    /// 跳变幅度（dB）。两侧都是低电平时跳变小，说明刀落在安静的地方。
    public let jumpDb: Double

    /// 是否在允许范围内。
    public let withinLimit: Bool

    public init(cutUs: Int64, peakBeforeDbfs: Double, peakAfterDbfs: Double, jumpDb: Double, limitDb: Double) {
        self.cutUs = cutUs
        self.peakBeforeDbfs = peakBeforeDbfs
        self.peakAfterDbfs = peakAfterDbfs
        self.jumpDb = jumpDb
        self.withinLimit = jumpDb <= limitDb
    }
}

/// 切点测量的汇总。
public struct CutReport: Codable, Equatable, Sendable {
    public let cuts: [CutMeasurement]
    /// 判定用的上限（dB）。
    public let limitDb: Double
    /// 测量窗口半径（微秒）。
    public let windowUs: Int64
    /// 是否有任何切点超限。
    public var hasFailure: Bool {
        cuts.contains { !$0.withinLimit }
    }

    public init(cuts: [CutMeasurement], limitDb: Double, windowUs: Int64) {
        self.cuts = cuts
        self.limitDb = limitDb
        self.windowUs = windowUs
    }
}

/// 音频测量工具（V6 自动测量）。
///
/// 只做纯计算：输入已经解码的音频和已知信息，输出结构化测量结果。
public enum AudioMeasurement {

    /// 偏移测量的容差：1 毫秒。
    public static let syncToleranceUs: Int64 = 1_000

    /// 切点峰值跳变上限：3 dB。
    public static let cutJumpLimitDb: Double = 3.0

    /// 切点两侧的测量窗口半径：20 毫秒（与 `AppConstants.audioCrossfadeUs` 一致）。
    public static let cutWindowUs: Int64 = AppConstants.audioCrossfadeUs

    /// 判定"有声音"的阈值（相对满幅）。
    ///
    /// 合成音频的静音段幅度是 0.001，这里取 0.01，远高于底噪、远低于有声段。
    public static let voiceThresholdRatio: Double = 0.01

    /// 测量一条轨的起始偏移。
    ///
    /// 找第一个超过阈值的样本，它的时间就是这条轨实际开始发声的位置。
    /// 整段都低于阈值时返回 nil——「测不出来」和「偏移为 0」是两回事，不能混为一谈。
    public static func measureStartOffset(wave: PCMWaveFile) -> Int64? {
        let threshold = Int32(Double(wave.fullScale) * voiceThresholdRatio)
        for frame in 0..<wave.frameCount {
            if wave.peak(inFrames: frame..<(frame + 1)) > threshold {
                return wave.us(forFrameIndex: frame)
            }
        }
        return nil
    }

    /// 测量一条轨的偏移并与声明值对比。
    public static func measureTrack(
        _ track: Track, wave: PCMWaveFile, toleranceUs: Int64 = syncToleranceUs
    ) -> SyncMeasurement {
        SyncMeasurement(
            trackId: track.id,
            trackType: track.type,
            file: track.file,
            declaredOffsetUs: track.startOffsetUs,
            measuredOffsetUs: measureStartOffset(wave: wave),
            toleranceUs: toleranceUs
        )
    }

    /// 测量一组切点的峰值跳变。
    ///
    /// - Parameters:
    ///   - cutPointsUs: 切点位置（源时间，微秒）。
    ///   - wave: 麦克风音轨。
    ///   - limitDb: 允许的最大跳变。
    ///   - windowUs: 切点两侧的测量窗口半径。
    public static func measureCuts(
        cutPointsUs: [Int64],
        wave: PCMWaveFile,
        limitDb: Double = cutJumpLimitDb,
        windowUs: Int64 = cutWindowUs
    ) -> CutReport {
        let cuts = cutPointsUs.map { cutUs -> CutMeasurement in
            let center = wave.frameIndex(forUs: cutUs)
            let radius = max(1, Int(windowUs * Int64(wave.sampleRate) / 1_000_000))

            let beforePeak = wave.peak(inFrames: (center - radius)..<center)
            let afterPeak = wave.peak(inFrames: center..<(center + radius))

            let beforeDb = decibels(peak: beforePeak, fullScale: wave.fullScale)
            let afterDb = decibels(peak: afterPeak, fullScale: wave.fullScale)

            return CutMeasurement(
                cutUs: cutUs,
                peakBeforeDbfs: beforeDb,
                peakAfterDbfs: afterDb,
                jumpDb: abs(afterDb - beforeDb),
                limitDb: limitDb
            )
        }

        return CutReport(cuts: cuts, limitDb: limitDb, windowUs: windowUs)
    }

    /// 找出时间线里真正的剪切边界：相邻两段状态不同（keep↔cut）的交界点。
    public static func cutPoints(in timeline: Timeline) -> [Int64] {
        var points: [Int64] = []
        let segments = timeline.segments
        for index in 1..<max(segments.count, 1) where segments.count > 1 {
            if segments[index].status != segments[index - 1].status {
                points.append(segments[index].sourceStartUs)
            }
        }
        return points
    }

    /// 测量剪辑拼接处的峰值跳变。
    ///
    /// 真正产生爆音的是去掉 `cut` 段之后，前一段 `keep` 尾部与后一段 `keep` 头部拼在一起的边界：
    /// 左侧窗口取前一段 `keep` 的最后 `windowUs`，右侧窗口取后一段 `keep` 的最初 `windowUs`。
    public static func measureSplices(
        timeline: Timeline,
        wave: PCMWaveFile,
        startOffsetUs: Int64 = 0,
        limitDb: Double = cutJumpLimitDb,
        windowUs: Int64 = cutWindowUs
    ) -> CutReport {
        let radius = max(1, Int(windowUs * Int64(wave.sampleRate) / 1_000_000))
        var cuts: [CutMeasurement] = []
        var previousKeepRange: TimeRange?
        var sawCutSinceLastKeep = false

        for segment in timeline.segments {
            switch segment.status {
            case .cut:
                sawCutSinceLastKeep = true
            case .keep:
                if sawCutSinceLastKeep, let prevKeep = previousKeepRange {
                    let exitUs = prevKeep.endUs
                    let exitFrame = wave.frameIndex(forUs: exitUs - startOffsetUs)
                    let prevStartFrame = wave.frameIndex(forUs: prevKeep.startUs - startOffsetUs)
                    let enterFrame = wave.frameIndex(forUs: segment.sourceStartUs - startOffsetUs)
                    let currEndFrame = wave.frameIndex(forUs: segment.sourceEndUs - startOffsetUs)

                    let beforeStart = max(prevStartFrame, exitFrame - radius)
                    let afterEnd = min(currEndFrame, enterFrame + radius)
                    let beforePeak = wave.peak(inFrames: beforeStart..<exitFrame)
                    let afterPeak = wave.peak(inFrames: enterFrame..<afterEnd)

                    let beforeDb = decibels(peak: beforePeak, fullScale: wave.fullScale)
                    let afterDb = decibels(peak: afterPeak, fullScale: wave.fullScale)

                    cuts.append(CutMeasurement(
                        cutUs: exitUs,
                        peakBeforeDbfs: beforeDb,
                        peakAfterDbfs: afterDb,
                        jumpDb: abs(afterDb - beforeDb),
                        limitDb: limitDb
                    ))
                }
                previousKeepRange = segment.range
                sawCutSinceLastKeep = false
            }
        }

        return CutReport(cuts: cuts, limitDb: limitDb, windowUs: windowUs)
    }

    /// 峰值 → dBFS。
    ///
    /// 峰值为 0 时返回 -120（数字静音的下限），而不是负无穷——JSON 不支持无穷大。
    public static func decibels(peak: Int32, fullScale: Int32) -> Double {
        guard peak > 0, fullScale > 0 else { return -120.0 }
        return 20.0 * log10(Double(peak) / Double(fullScale))
    }
}
