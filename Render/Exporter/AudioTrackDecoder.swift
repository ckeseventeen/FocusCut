import Foundation
import AVFoundation
import CoreMedia
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 将 MOV/MP4 内嵌音轨解码为导出混音器使用的 48 kHz 24-bit PCM。
enum AudioTrackDecoder {

    static func decode(from url: URL) async throws -> PCMWaveFile? {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { return nil }

        let descriptions = try await track.load(.formatDescriptions)
        let channels = descriptions.first.flatMap { description in
            CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee.mChannelsPerFrame
        }.map { max(1, min(2, Int($0))) } ?? 2
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AppConstants.defaultAudioSampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw VideoExportError.audioDecodingFailed(error.localizedDescription)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VideoExportError.audioDecodingFailed("无法创建解码输出：\(url.lastPathComponent)")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw VideoExportError.audioDecodingFailed(reader.error?.localizedDescription ?? "无法启动音频解码")
        }

        var samples: [Int32] = []
        var trailingBytes: [UInt8] = []
        while reader.status == .reading {
            if Task.isCancelled {
                reader.cancelReading()
                throw VideoExportError.cancelled
            }
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let length = CMBlockBufferGetDataLength(blockBuffer)
            guard length > 0 else { continue }
            var bytes = Data(count: length)
            let copyStatus = bytes.withUnsafeMutableBytes { destination -> OSStatus in
                guard let base = destination.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: length,
                    destination: base
                )
            }
            guard copyStatus == kCMBlockBufferNoErr else {
                throw VideoExportError.audioDecodingFailed("读取音频样本失败（status=\(copyStatus)）")
            }
            append24BitSamples(from: bytes, carry: &trailingBytes, to: &samples)
        }

        if reader.status == .failed {
            throw VideoExportError.audioDecodingFailed(reader.error?.localizedDescription ?? "音频解码失败")
        }
        guard trailingBytes.isEmpty else {
            throw VideoExportError.audioDecodingFailed("解码结果包含不完整的 PCM 样本")
        }
        guard !samples.isEmpty else { return nil }
        return PCMWaveFile(
            sampleRate: AppConstants.defaultAudioSampleRate,
            channels: channels,
            bitsPerSample: 24,
            samples: samples
        )
    }

    private static func append24BitSamples(from data: Data, carry: inout [UInt8], to samples: inout [Int32]) {
        data.withUnsafeBytes { rawBytes in
            guard let base = rawBytes.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = data.count
            var index = 0
            if !carry.isEmpty {
                while carry.count < 3 && index < count {
                    carry.append(base[index])
                    index += 1
                }
                if carry.count == 3 {
                    samples.append(signed24(carry[0], carry[1], carry[2]))
                    carry.removeAll(keepingCapacity: true)
                }
            }
            while index + 2 < count {
                samples.append(signed24(base[index], base[index + 1], base[index + 2]))
                index += 3
            }
            while index < count {
                carry.append(base[index])
                index += 1
            }
        }
    }

    private static func signed24(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8) -> Int32 {
        var value = Int32(b0) | (Int32(b1) << 8) | (Int32(b2) << 16)
        if value & 0x80_0000 != 0 { value -= 0x100_0000 }
        return value
    }
}
