import Foundation

/// 流式 48kHz 24-bit PCM WAV 写入器（D6：边录边落盘，停止或修复时回填头部大小）。
///
/// 非 `Sendable`，由麦克风采集队列独占访问。
final class StreamingWaveWriter {

    private let outputURL: URL
    private let sampleRate: Int
    private let channels: Int
    private let bitsPerSample: Int
    private let handle: FileHandle
    private var dataBytesWritten: UInt32 = 0
    private var closed = false

    init(
        outputURL: URL,
        sampleRate: Int = 48_000,
        channels: Int = 1,
        bitsPerSample: Int = 24
    ) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: outputURL.path) {
            try manager.removeItem(at: outputURL)
        }
        try manager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        manager.createFile(atPath: outputURL.path, contents: nil)

        self.outputURL = outputURL
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitsPerSample = bitsPerSample
        self.handle = try FileHandle(forWritingTo: outputURL)

        let header = Self.makeHeader(
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: bitsPerSample,
            dataSize: 0
        )
        try handle.write(contentsOf: header)
    }

    func append(pcmData: Data) throws {
        guard !closed, !pcmData.isEmpty else { return }
        try handle.write(contentsOf: pcmData)
        let added = UInt32(clamping: pcmData.count)
        dataBytesWritten = dataBytesWritten &+ added
    }

    func close() throws {
        guard !closed else { return }
        closed = true
        try handle.seek(toOffset: 0)
        let header = Self.makeHeader(
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: bitsPerSample,
            dataSize: dataBytesWritten
        )
        try handle.write(contentsOf: header)
        try handle.synchronize()
        try handle.close()
    }

    /// 修复因进程被强杀导致 header 未回填的 WAV 文件（供 CrashRecovery 调用）。
    static func repairHeaderIfNeeded(at url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let sizeNumber = attributes[.size] as? NSNumber else { return }
        let fileSize = sizeNumber.int64Value
        guard fileSize >= 44 else { return }

        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }

        let headerData = try handle.read(upToCount: 44) ?? Data()
        guard headerData.count == 44 else { return }

        let actualDataSize = UInt32(clamping: fileSize - 44)
        let riffSize = actualDataSize &+ 36

        var riffBytes = Data(capacity: 4)
        appendLE(riffSize, to: &riffBytes)
        try handle.seek(toOffset: 4)
        try handle.write(contentsOf: riffBytes)

        var dataBytes = Data(capacity: 4)
        appendLE(actualDataSize, to: &dataBytes)
        try handle.seek(toOffset: 40)
        try handle.write(contentsOf: dataBytes)
        try handle.synchronize()
    }

    static func makeHeader(sampleRate: Int, channels: Int, bitsPerSample: Int, dataSize: UInt32) -> Data {
        let bytesPerSample = bitsPerSample / 8
        let byteRate = UInt32(sampleRate * channels * bytesPerSample)
        let blockAlign = UInt16(channels * bytesPerSample)

        var data = Data(capacity: 44)
        data.append(contentsOf: Array("RIFF".utf8))
        appendLE(dataSize &+ 36, to: &data)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLE(UInt32(16), to: &data)
        appendLE(UInt16(1), to: &data)
        appendLE(UInt16(channels), to: &data)
        appendLE(UInt32(sampleRate), to: &data)
        appendLE(byteRate, to: &data)
        appendLE(blockAlign, to: &data)
        appendLE(UInt16(bitsPerSample), to: &data)
        data.append(contentsOf: Array("data".utf8))
        appendLE(dataSize, to: &data)
        return data
    }

    private static func appendLE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func appendLE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }
}
