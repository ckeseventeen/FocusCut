import Foundation
import AVFoundation
import CoreMedia
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 从任意外部视频或音频文件中流式提取 48kHz 24-bit PCM WAV（兼容 `PCMWaveFile` / 转写 / D7 静音切点）。
public enum MediaAudioExtractor {

    public struct ExtractedAudioInfo: Sendable, Equatable {
        public let durationUs: Int64
        public let sampleRate: Int
        public let channels: Int
    }

    /// 尝试从 `sourceURL` 提取第一条音轨写入 `outputURL`。
    ///
    /// 若媒体不含任何音轨返回 `nil`；若含音轨但解码失败则抛出明确错误。
    public static func extractIfPresent(
        from sourceURL: URL,
        to outputURL: URL
    ) async throws -> ExtractedAudioInfo? {
        let isWav = sourceURL.pathExtension.lowercased() == "wav"
        if isWav, let info = try copyExactPCMWaveIfMatched(from: sourceURL, to: outputURL) {
            return info
        }

        let asset = AVURLAsset(url: sourceURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        if audioTracks.isEmpty {
            if isWav {
                return try normalizeWaveFallback(from: sourceURL, to: outputURL)
            }
            return nil
        }
        let track = audioTracks[0]

        do {
            return try await extractWithAssetReader(asset: asset, track: track, to: outputURL)
        } catch let error as CancellationError {
            throw error
        } catch {
            if isWav, let fallback = try? normalizeWaveFallback(from: sourceURL, to: outputURL) {
                return fallback
            }
            throw error
        }
    }

    private static func extractWithAssetReader(
        asset: AVURLAsset,
        track: AVAssetTrack,
        to outputURL: URL
    ) async throws -> ExtractedAudioInfo? {

        let formatDescriptions = try await track.load(.formatDescriptions)
        var detectedChannels = 1
        if let desc = formatDescriptions.first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
            detectedChannels = max(1, min(2, Int(asbd.mChannelsPerFrame)))
        }

        let targetSampleRate = AppConstants.defaultAudioSampleRate
        let bitsPerSample = 24
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSampleRate,
            AVNumberOfChannelsKey: detectedChannels,
            AVLinearPCMBitDepthKey: bitsPerSample,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw MediaImportError.audioExtractionFailed(error.localizedDescription)
        }

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw MediaImportError.audioExtractionFailed("无法创建音频解码输出")
        }
        reader.add(output)

        guard reader.startReading() else {
            throw MediaImportError.audioExtractionFailed(reader.error?.localizedDescription ?? "无法启动音频解码")
        }

        let writer = try StreamingWaveWriter(
            outputURL: outputURL,
            sampleRate: targetSampleRate,
            channels: detectedChannels,
            bitsPerSample: bitsPerSample
        )

        var totalBytesWritten: Int64 = 0
        do {
            while reader.status == .reading {
                if Task.isCancelled {
                    reader.cancelReading()
                    try? writer.close()
                    try? FileManager.default.removeItem(at: outputURL)
                    throw CancellationError()
                }
                guard let sampleBuffer = output.copyNextSampleBuffer() else {
                    break
                }
                if let pcmData = copyPCMData(from: sampleBuffer), !pcmData.isEmpty {
                    try writer.append(pcmData: pcmData)
                    totalBytesWritten += Int64(pcmData.count)
                }
            }
            if reader.status == .failed {
                throw MediaImportError.audioExtractionFailed(reader.error?.localizedDescription ?? "音频解码失败")
            }
            try writer.close()
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }

        let bytesPerFrame = Int64(detectedChannels * (bitsPerSample / 8))
        let totalFrames = bytesPerFrame > 0 ? totalBytesWritten / bytesPerFrame : 0
        guard totalFrames > 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            return nil
        }

        let durationUs = totalFrames * 1_000_000 / Int64(targetSampleRate)
        return ExtractedAudioInfo(
            durationUs: durationUs,
            sampleRate: targetSampleRate,
            channels: detectedChannels
        )
    }

    private static func copyExactPCMWaveIfMatched(from sourceURL: URL, to outputURL: URL) throws -> ExtractedAudioInfo? {
        guard let metadata = try readPCMMetadata(from: sourceURL),
              metadata.sampleRate == AppConstants.defaultAudioSampleRate,
              metadata.bitsPerSample == 24,
              (1...2).contains(metadata.channels) else {
            return nil
        }
        let manager = FileManager.default
        if manager.fileExists(atPath: outputURL.path) {
            try manager.removeItem(at: outputURL)
        }
        try manager.copyItem(at: sourceURL, to: outputURL)
        return ExtractedAudioInfo(
            durationUs: metadata.durationUs,
            sampleRate: metadata.sampleRate,
            channels: metadata.channels
        )
    }

    private static func normalizeWaveFallback(from sourceURL: URL, to outputURL: URL) throws -> ExtractedAudioInfo? {

        let data = try Data(contentsOf: sourceURL)
        let wave: PCMWaveFile
        do {
            wave = try PCMWaveFile(data: data)
        } catch let error as PCMWaveError {
            switch error {
            case .unsupportedFormat, .unsupportedBitDepth:
                return nil
            case .truncated, .notRIFF, .notWAVE, .missingFormat, .dataChunkNotFound:
                throw MediaImportError.audioExtractionFailed("WAV 文件头无效：\(sourceURL.lastPathComponent)")
            }
        }
        guard wave.frameCount > 0 else { return nil }

        let normalized: PCMWaveFile
        normalized = normalize(wave)
        try normalized.encoded().write(to: outputURL, options: .atomic)
        return ExtractedAudioInfo(
            durationUs: normalized.durationUs,
            sampleRate: normalized.sampleRate,
            channels: normalized.channels
        )
    }

    private struct PCMMetadata {
        let sampleRate: Int
        let channels: Int
        let bitsPerSample: Int
        let durationUs: Int64
    }

    private static func readPCMMetadata(from url: URL) throws -> PCMMetadata? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 12), header.count == 12,
              header.prefix(4) == Data("RIFF".utf8),
              header.subdata(in: 8..<12) == Data("WAVE".utf8) else {
            return nil
        }

        var format: (tag: UInt16, channels: Int, sampleRate: Int, bits: Int)?
        var dataSize: Int64 = 0
        while let chunkHeader = try handle.read(upToCount: 8), chunkHeader.count == 8 {
            let name = chunkHeader.prefix(4)
            let size = Int(Self.readUInt32(chunkHeader, at: 4))
            if name == Data("fmt ".utf8), size >= 16,
               let bytes = try handle.read(upToCount: 16), bytes.count == 16 {
                format = (
                    Self.readUInt16(bytes, at: 0),
                    Int(Self.readUInt16(bytes, at: 2)),
                    Int(Self.readUInt32(bytes, at: 4)),
                    Int(Self.readUInt16(bytes, at: 14))
                )
                let currentOffset = try handle.offset()
                try handle.seek(toOffset: currentOffset + UInt64(size - 16 + (size % 2)))
            } else if name == Data("data".utf8) {
                dataSize = Int64(size)
                break
            } else {
                let currentOffset = try handle.offset()
                try handle.seek(toOffset: currentOffset + UInt64(size + (size % 2)))
            }
        }

        guard let format, format.tag == 1, format.channels > 0,
              format.sampleRate > 0, format.bits == 16 || format.bits == 24 else {
            return nil
        }
        let bytesPerFrame = format.channels * (format.bits / 8)
        guard bytesPerFrame > 0, dataSize >= Int64(bytesPerFrame) else { return nil }
        let frames = dataSize / Int64(bytesPerFrame)
        return PCMMetadata(
            sampleRate: format.sampleRate,
            channels: format.channels,
            bitsPerSample: format.bits,
            durationUs: frames * 1_000_000 / Int64(format.sampleRate)
        )
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func normalize(_ wave: PCMWaveFile) -> PCMWaveFile {
        let channels = max(1, min(2, wave.channels))
        let targetRate = AppConstants.defaultAudioSampleRate
        let outputFrames = max(1, Int((Int64(wave.frameCount) * Int64(targetRate)) / Int64(max(1, wave.sampleRate))))
        var samples = [Int32](repeating: 0, count: outputFrames * channels)
        let ratio = Double(wave.sampleRate) / Double(targetRate)
        for outputFrame in 0..<outputFrames {
            let exactPos = Double(outputFrame) * ratio
            let idx0 = min(max(0, wave.frameCount - 1), Int(exactPos))
            let idx1 = min(max(0, wave.frameCount - 1), idx0 + 1)
            let frac = exactPos - Double(idx0)
            for channel in 0..<channels {
                let sourceChannel = wave.channels == 1 ? 0 : channel
                let v0 = Double(wave.samples[idx0 * wave.channels + sourceChannel])
                let v1 = Double(wave.samples[idx1 * wave.channels + sourceChannel])
                let interpolated = v0 + (v1 - v0) * frac
                let scaled = wave.bitsPerSample == 16 ? interpolated * 256.0 : interpolated
                samples[outputFrame * channels + channel] = Int32(scaled.rounded())
            }
        }
        return PCMWaveFile(
            sampleRate: targetRate,
            channels: channels,
            bitsPerSample: 24,
            samples: samples
        )
    }

    private static func copyPCMData(from sampleBuffer: CMSampleBuffer) -> Data? {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            return nil
        }
        let length = CMBlockBufferGetDataLength(blockBuffer)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(
                blockBuffer,
                atOffset: 0,
                dataLength: length,
                destination: baseAddress
            )
        }
        return status == kCMBlockBufferNoErr ? data : nil
    }
}
