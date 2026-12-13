import Foundation
import AVFoundation
import CoreMedia
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 与视频帧循环同步交织推入音频样本的辅助泵（防止单轨领先造成 `AVAssetWriter` interleaver 死锁）。
final class AudioFeedPump {

    private let wave: PCMWaveFile
    private let input: AVAssetWriterInput
    private let writer: AVAssetWriter
    private let formatDesc: CMAudioFormatDescription
    private let chunkFrames = 4_096
    private var cursor = 0
    private var didMarkFinished = false

    init(wave: PCMWaveFile, input: AVAssetWriterInput, writer: AVAssetWriter) throws {
        self.wave = wave
        self.input = input
        self.writer = writer

        let bytesPerFrame = UInt32(wave.channels * MemoryLayout<Int16>.size)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(wave.sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(wave.channels),
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        guard status == noErr, let desc else {
            throw VideoExportError.writerFailed("创建音频格式描述失败（status=\(status)）")
        }
        self.formatDesc = desc
    }

    func pumpUpTo(targetUs: Int64) throws {
        if cursor >= wave.frameCount {
            markFinished()
            return
        }
        let targetFrame = min(wave.frameCount, wave.frameIndex(forUs: targetUs))
        while cursor < targetFrame && input.isReadyForMoreMediaData {
            try appendNextChunk()
        }
        if cursor >= wave.frameCount {
            markFinished()
        }
    }

    @discardableResult
    func pumpNextChunkIfReady() throws -> Bool {
        if cursor >= wave.frameCount {
            markFinished()
            return false
        }
        guard input.isReadyForMoreMediaData else {
            return false
        }
        try appendNextChunk()
        if cursor >= wave.frameCount {
            markFinished()
        }
        return true
    }

    func flushRemaining() async throws {
        var idleSince = Date()
        while cursor < wave.frameCount {
            if Task.isCancelled { throw VideoExportError.cancelled }
            guard writer.status == .writing else {
                throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "音频写入中止")
            }
            if input.isReadyForMoreMediaData {
                try appendNextChunk()
                idleSince = Date()
            } else {
                if Date().timeIntervalSince(idleSince) > 30 {
                    throw VideoExportError.writerFailed("音频编码器等待超时")
                }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        markFinished()
    }

    func markFinished() {
        guard !didMarkFinished else { return }
        didMarkFinished = true
        if writer.status == .writing {
            input.markAsFinished()
        }
    }

    private func appendNextChunk() throws {
        guard cursor < wave.frameCount else { return }
        guard writer.status == .writing else {
            throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "音频写入器已失败")
        }

        let count = min(chunkFrames, wave.frameCount - cursor)
        let sampleCount = count * wave.channels
        var pcm16 = [Int16](repeating: 0, count: sampleCount)
        let shift = wave.bitsPerSample == 24 ? 8 : 0

        for i in 0..<sampleCount {
            let raw = wave.samples[cursor * wave.channels + i]
            pcm16[i] = Int16(max(-32_768, min(32_767, raw >> shift)))
        }

        let byteCount = sampleCount * MemoryLayout<Int16>.size
        var blockBuffer: CMBlockBuffer?
        let bbStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: CMBlockBufferFlags(kCMBlockBufferAssureMemoryNowFlag),
            blockBufferOut: &blockBuffer
        )
        guard bbStatus == kCMBlockBufferNoErr, let blockBuffer else {
            throw VideoExportError.writerFailed("创建音频缓冲失败（status=\(bbStatus)）")
        }
        let assureStatus = CMBlockBufferAssureBlockMemory(blockBuffer)
        guard assureStatus == kCMBlockBufferNoErr else {
            throw VideoExportError.writerFailed("分配音频内存块失败（status=\(assureStatus)）")
        }

        let replaceStatus = pcm16.withUnsafeBytes { ptr -> OSStatus in
            guard let base = ptr.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else {
            throw VideoExportError.writerFailed("填充音频 PCM 数据失败（status=\(replaceStatus)）")
        }

        let pts = CMTime(value: Int64(cursor), timescale: CMTimeScale(wave.sampleRate))
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: count,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sampleBuffer else {
            throw VideoExportError.writerFailed("创建音频 CMSampleBuffer 失败（status=\(sbStatus)）")
        }
        guard input.append(sampleBuffer) else {
            throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "写入音频样本失败")
        }
        cursor += count
    }
}
