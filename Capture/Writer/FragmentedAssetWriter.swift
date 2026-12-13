import Foundation
import AVFoundation
import CoreMedia
import os
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 单条采集轨道的共享时序状态（跨采集回调线程与控制 actor 线程安全）。
public struct TrackTimingState: Sendable {
    public var firstSampleHostUs: Int64?
    public var pauseOffsetAtFirstSampleUs: Int64 = 0
    public var lastSampleHostUs: Int64?
    public var pausedStartedHostUs: Int64?
    public var accumulatedPauseUs: Int64 = 0
    public var isPaused: Bool = false
    public var isFinished: Bool = false
    public var sampleCount: Int = 0
}

/// 轨道计时器：在锁内采样主机时钟，扣减首帧后的暂停时长并计算 `startOffsetUs`。
public final class TrackTimingController: Sendable {

    private let sessionStartHostUs: Int64
    private let lock: OSAllocatedUnfairLock<TrackTimingState>

    public init(sessionStartHostUs: Int64) {
        self.sessionStartHostUs = sessionStartHostUs
        self.lock = OSAllocatedUnfairLock(initialState: TrackTimingState())
    }

    public func pause(atHostUs hostUs: Int64? = nil) {
        lock.withLock { state in
            guard !state.isPaused, !state.isFinished else { return }
            state.isPaused = true
            state.pausedStartedHostUs = hostUs ?? CaptureClock.hostNowUs()
        }
    }

    public func resume(atHostUs hostUs: Int64? = nil) {
        lock.withLock { state in
            guard state.isPaused, !state.isFinished else { return }
            let now = hostUs ?? CaptureClock.hostNowUs()
            if let started = state.pausedStartedHostUs {
                state.accumulatedPauseUs += max(0, now - started)
            }
            state.pausedStartedHostUs = nil
            state.isPaused = false
        }
    }

    /// 评估一个新样本是否应该写入，以及减去首帧之后暂停偏移的媒体时间戳（微秒）。
    public func acceptSample(hostUs: Int64? = nil) -> (shouldWrite: Bool, mediaTimeUs: Int64) {
        lock.withLock { state in
            guard !state.isPaused, !state.isFinished else {
                return (false, 0)
            }
            let now = hostUs ?? CaptureClock.hostNowUs()
            if state.firstSampleHostUs == nil {
                state.firstSampleHostUs = now
                state.pauseOffsetAtFirstSampleUs = state.accumulatedPauseUs
            }
            state.lastSampleHostUs = now
            state.sampleCount += 1
            let first = state.firstSampleHostUs ?? now
            let pauseSinceFirst = max(0, state.accumulatedPauseUs - state.pauseOffsetAtFirstSampleUs)
            let adjusted = (now - first) - pauseSinceFirst
            guard adjusted >= 0 else {
                return (false, 0)
            }
            return (true, adjusted)
        }
    }

    /// 将同一路媒体中的音频时间戳（主机时钟域）映射到与视频一致的 0 基准媒体时间。
    public func audioMediaTimeUs(sampleHostUs: Int64?) -> Int64? {
        lock.withLock { state in
            guard !state.isPaused, !state.isFinished,
                  let first = state.firstSampleHostUs else {
                return nil
            }
            let now = CaptureClock.hostNowUs()
            let effectiveHostUs: Int64
            if let sampleHostUs, abs(sampleHostUs - now) < 5_000_000 {
                effectiveHostUs = sampleHostUs
            } else {
                effectiveHostUs = now
            }
            let pauseSinceFirst = max(0, state.accumulatedPauseUs - state.pauseOffsetAtFirstSampleUs)
            let adjusted = (effectiveHostUs - first) - pauseSinceFirst
            return adjusted >= 0 ? adjusted : nil
        }
    }

    public func markFinished() -> TrackTimingState {
        lock.withLock { state in
            state.isFinished = true
            return state
        }
    }

    public var snapshot: TrackTimingState {
        lock.withLock { $0 }
    }

    public var startOffsetUs: Int64 {
        lock.withLock { state in
            guard let first = state.firstSampleHostUs else { return 0 }
            return max(0, (first - sessionStartHostUs) - state.pauseOffsetAtFirstSampleUs)
        }
    }
}

/// 分片 `AVAssetWriter`（2 秒一个 fragment，落实 D6 崩溃恢复）。
///
/// 非 `Sendable`，由其所属采集源的专有串行 `DispatchQueue` 独占访问。
final class FragmentedMovieWriter {

    enum WriterError: Error, LocalizedError, Sendable {
        case cannotAddVideoInput
        case cannotAddAudioInput
        case writerFailed(String)

        var errorDescription: String? {
            switch self {
            case .cannotAddVideoInput: return "无法为视频文件添加视频轨道输入"
            case .cannotAddAudioInput: return "无法为视频文件添加音频轨道输入"
            case .writerFailed(let msg): return msg
            }
        }
    }

    private static let logger = Logger(subsystem: "local.focuscut.capture", category: "FragmentedMovieWriter")

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let timing: TrackTimingController
    private var started = false
    private var failedToStart = false
    private var lastVideoPtsUs: Int64 = -1
    private var lastAudioPtsUs: Int64 = -1
    private var recordedError: String?

    init(
        outputURL: URL,
        width: Int,
        height: Int,
        fps: Int,
        includeAudio: Bool,
        timing: TrackTimingController
    ) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: outputURL.path) {
            try manager.removeItem(at: outputURL)
        }
        try manager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        // D6：每 2 秒写入一个独立的 moof/mdat 片段，异常断电时前面已写片段保持可读。
        writer.movieFragmentInterval = CaptureClock.cmTime(fromUs: AppConstants.movieFragmentIntervalUs)
        writer.shouldOptimizeForNetworkUse = false

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: max(2, width - (width % 2)),
            AVVideoHeightKey: max(2, height - (height % 2)),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: width >= 3840 ? 28_000_000 : 12_000_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(vInput) else { throw WriterError.cannotAddVideoInput }
        writer.add(vInput)

        var aInput: AVAssetWriterInput?
        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: AppConstants.defaultAudioSampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw WriterError.cannotAddAudioInput }
            writer.add(input)
            aInput = input
        }

        self.writer = writer
        self.videoInput = vInput
        self.audioInput = aInput
        self.timing = timing
    }

    func recordExternalError(_ message: String) {
        if recordedError == nil {
            recordedError = message
        }
    }

    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        guard CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
        let decision = timing.acceptSample()
        guard decision.shouldWrite else { return }

        let ptsUs = lastVideoPtsUs >= 0 ? max(decision.mediaTimeUs, lastVideoPtsUs + 1) : decision.mediaTimeUs
        let pts = CaptureClock.cmTime(fromUs: ptsUs)

        if !started {
            guard !failedToStart, writer.status == .unknown else { return }
            guard writer.startWriting() else {
                failedToStart = true
                let msg = writer.error?.localizedDescription ?? "AVAssetWriter 启动失败"
                recordExternalError(msg)
                Self.logger.error("AVAssetWriter startWriting failed: \(msg, privacy: .public)")
                return
            }
            writer.startSession(atSourceTime: .zero)
            started = true
        }
        guard writer.status == .writing, videoInput.isReadyForMoreMediaData else { return }

        guard let retimed = retimeVideo(sampleBuffer: sampleBuffer, pts: pts) else {
            Self.logger.error("视频样本重定时间戳失败，丢弃该帧以避免写入主机开机时间 PTS")
            return
        }
        if videoInput.append(retimed) {
            lastVideoPtsUs = ptsUs
        } else if writer.status == .failed {
            recordExternalError(writer.error?.localizedDescription ?? "写入视频样本失败")
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        guard started, writer.status == .writing,
              let audioInput, audioInput.isReadyForMoreMediaData else { return }

        let origPts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let sampleHostUs: Int64? = (origPts.isValid && !origPts.isIndefinite)
            ? CaptureClock.microseconds(from: origPts)
            : nil
        guard let mediaUs = timing.audioMediaTimeUs(sampleHostUs: sampleHostUs) else { return }
        guard lastAudioPtsUs < 0 || mediaUs > lastAudioPtsUs else { return }

        let targetPts = CaptureClock.cmTime(fromUs: mediaUs)
        guard let retimed = retimeAudio(sampleBuffer: sampleBuffer, newStartPts: targetPts) else {
            Self.logger.error("音频样本重定时间戳失败，丢弃该音频包以避免破坏媒体时长")
            return
        }
        if audioInput.append(retimed) {
            lastAudioPtsUs = mediaUs
        } else if writer.status == .failed {
            recordExternalError(writer.error?.localizedDescription ?? "写入音频样本失败")
        }
    }

    func finish(completion: @escaping @Sendable () -> Void) {
        _ = timing.markFinished()
        guard started, writer.status == .writing else {
            completion()
            return
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        writer.finishWriting {
            completion()
        }
    }

    func verifyStatus() throws {
        if writer.status == .failed {
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? recordedError ?? "未知写入错误")
        }
        if let recordedError {
            throw WriterError.writerFailed(recordedError)
        }
    }

    private func retimeVideo(sampleBuffer: CMSampleBuffer, pts: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count
        ) == noErr, count > 0 else { return nil }

        var info = Array(repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer, entryCount: count, arrayToFill: &info, entriesNeededOut: &count
        ) == noErr else { return nil }

        for idx in 0..<info.count {
            info[idx].presentationTimeStamp = pts
            info[idx].decodeTimeStamp = .invalid
        }

        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: info.count,
            sampleTimingArray: &info,
            sampleBufferOut: &copy
        ) == noErr else { return nil }
        return copy
    }

    private func retimeAudio(sampleBuffer: CMSampleBuffer, newStartPts: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count
        ) == noErr, count > 0 else { return nil }

        var info = Array(repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer, entryCount: count, arrayToFill: &info, entriesNeededOut: &count
        ) == noErr else { return nil }

        let origStart = info[0].presentationTimeStamp
        let delta = origStart.isValid ? CMTimeSubtract(origStart, newStartPts) : .zero
        for idx in 0..<info.count {
            if info[idx].presentationTimeStamp.isValid && origStart.isValid {
                info[idx].presentationTimeStamp = CMTimeSubtract(info[idx].presentationTimeStamp, delta)
            } else {
                info[idx].presentationTimeStamp = newStartPts
            }
            info[idx].decodeTimeStamp = .invalid
        }

        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: info.count,
            sampleTimingArray: &info,
            sampleBufferOut: &copy
        ) == noErr else { return nil }
        return copy
    }
}
