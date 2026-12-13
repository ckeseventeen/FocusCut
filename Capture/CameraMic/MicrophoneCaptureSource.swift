import Foundation
import AVFoundation
import CoreMedia
import os
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 麦克风独立采集器，写出 48kHz 24-bit PCM WAV（`media/mic.wav`）。
public actor MicrophoneCaptureSource {

    public enum CaptureError: Error, LocalizedError, Sendable {
        case deviceNotFound(String)
        case cannotCreateInput(String)
        case cannotAddOutput
        case alreadyRunning
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .deviceNotFound(let id): return "未找到麦克风设备：\(id)"
            case .cannotCreateInput(let msg): return msg
            case .cannotAddOutput: return "无法添加麦克风输出"
            case .alreadyRunning: return "麦克风采集正在运行中"
            case .writeFailed(let msg): return "麦克风写入失败：\(msg)"
            }
        }
    }

    private var session: AVCaptureSession?
    private var delegate: MicDelegate?
    private let timing: TrackTimingController

    public init(sessionStartHostUs: Int64) {
        self.timing = TrackTimingController(sessionStartHostUs: sessionStartHostUs)
    }

    /// 枚举可用麦克风，优先桌面/外接麦（遵循 ui.md §2 避免 iPhone 麦与 Mac 外放回声）。
    public static func availableMicrophones() -> [AVDeviceDescriptor] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices
            .map { dev in
                let name = dev.localizedName
                let isContinuity = name.lowercased().contains("iphone")
                let isDesktopOrExternal = (dev.deviceType == .external || !isContinuity)
                return AVDeviceDescriptor(
                    id: dev.uniqueID,
                    name: name,
                    isExternalOrDesktop: isDesktopOrExternal
                )
            }
            .sorted { lhs, rhs in
                lhs.isExternalOrDesktop && !rhs.isExternalOrDesktop
            }
    }

    public func start(deviceID: String?, outputURL: URL) throws {
        guard session == nil else { throw CaptureError.alreadyRunning }
        let device: AVCaptureDevice?
        if let deviceID {
            device = AVCaptureDevice(uniqueID: deviceID)
        } else if let preferred = Self.availableMicrophones().first {
            device = AVCaptureDevice(uniqueID: preferred.id)
        } else {
            device = AVCaptureDevice.default(for: .audio)
        }
        guard let device else {
            throw CaptureError.deviceNotFound(deviceID ?? "默认麦克风")
        }

        let session = AVCaptureSession()
        session.beginConfiguration()

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            session.commitConfiguration()
            throw CaptureError.cannotCreateInput(error.localizedDescription)
        }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw CaptureError.cannotCreateInput("无法添加麦克风输入")
        }
        session.addInput(input)

        let waveWriter = try StreamingWaveWriter(
            outputURL: outputURL,
            sampleRate: AppConstants.defaultAudioSampleRate,
            channels: 1,
            bitsPerSample: 24
        )
        let queue = DispatchQueue(label: "local.focuscut.miccapture.writer")
        let handler = MicDelegate(writer: waveWriter, timing: timing, queue: queue)

        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AppConstants.defaultAudioSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        output.setSampleBufferDelegate(handler, queue: queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CaptureError.cannotAddOutput
        }
        session.addOutput(output)

        session.commitConfiguration()
        self.delegate = handler
        self.session = session
        session.startRunning()
    }

    public func pause() {
        timing.pause()
    }

    public func resume() {
        timing.resume()
    }

    public func stop() throws -> Int64 {
        session?.stopRunning()
        session = nil
        try delegate?.close()
        delegate = nil
        return timing.startOffsetUs
    }

    public var startOffsetUs: Int64 {
        timing.startOffsetUs
    }
}

private final class MicDelegate: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private static let logger = Logger(subsystem: "local.focuscut.capture", category: "MicrophoneCaptureSource")

    private let writer: StreamingWaveWriter
    private let timing: TrackTimingController
    private let queue: DispatchQueue
    private var firstWriteError: Error?

    init(writer: StreamingWaveWriter, timing: TrackTimingController, queue: DispatchQueue) {
        self.writer = writer
        self.timing = timing
        self.queue = queue
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard CMSampleBufferDataIsReady(sampleBuffer), firstWriteError == nil else { return }
        let decision = timing.acceptSample()
        guard decision.shouldWrite, let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        let totalLength = CMBlockBufferGetDataLength(block)
        guard totalLength > 0 else { return }

        // 使用 CMBlockBufferCopyDataBytes 安全拷贝，兼容非连续多段 CMBlockBuffer，防止堆越界读。
        var data = Data(count: totalLength)
        let copyStatus = data.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferCopyDataBytes(
                block,
                atOffset: 0,
                dataLength: totalLength,
                destination: baseAddress
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            let err = MicrophoneCaptureSource.CaptureError.writeFailed("音频缓冲拷贝失败（status=\(copyStatus)）")
            firstWriteError = err
            Self.logger.error("\(err.localizedDescription, privacy: .public)")
            return
        }

        do {
            try writer.append(pcmData: data)
        } catch {
            firstWriteError = MicrophoneCaptureSource.CaptureError.writeFailed(error.localizedDescription)
            Self.logger.error("麦克风 WAV 写入失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    func close() throws {
        try queue.sync {
            _ = timing.markFinished()
            var closeError: Error?
            do {
                try writer.close()
            } catch {
                closeError = error
            }
            if let firstWriteError {
                throw firstWriteError
            }
            if let closeError {
                throw closeError
            }
        }
    }
}
