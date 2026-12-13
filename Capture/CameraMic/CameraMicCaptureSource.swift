import Foundation
import AVFoundation
import CoreMedia
import os
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 可选的摄像头或麦克风设备摘要（供 UI 展示）。
public struct AVDeviceDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let isExternalOrDesktop: Bool

    public init(id: String, name: String, isExternalOrDesktop: Bool) {
        self.id = id
        self.name = name
        self.isExternalOrDesktop = isExternalOrDesktop
    }
}

/// 摄像头（含 Continuity Camera）独立采集器，写出 `media/camera.mov`。
public actor CameraCaptureSource {

    public enum CaptureError: Error, Sendable {
        case deviceNotFound(String)
        case cannotCreateInput(String)
        case cannotAddOutput
        case alreadyRunning
    }

    private var session: AVCaptureSession?
    private var delegate: CameraDelegate?
    private let timing: TrackTimingController

    public init(sessionStartHostUs: Int64) {
        self.timing = TrackTimingController(sessionStartHostUs: sessionStartHostUs)
    }

    public static func availableCameras() -> [AVDeviceDescriptor] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices.map { dev in
            AVDeviceDescriptor(
                id: dev.uniqueID,
                name: dev.localizedName,
                isExternalOrDesktop: dev.deviceType != .builtInWideAngleCamera
            )
        }
    }

    public func start(
        deviceID: String?,
        outputURL: URL,
        fps: Int,
        onPreviewFrame: (@Sendable (CGImage) -> Void)? = nil
    ) throws {
        guard session == nil else { throw CaptureError.alreadyRunning }
        let device: AVCaptureDevice?
        if let deviceID {
            device = AVCaptureDevice(uniqueID: deviceID)
        } else {
            device = AVCaptureDevice.default(for: .video)
        }
        guard let device else {
            throw CaptureError.deviceNotFound(deviceID ?? "默认摄像头")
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
            throw CaptureError.cannotCreateInput("无法添加摄像头输入")
        }
        session.addInput(input)

        let queue = DispatchQueue(label: "local.focuscut.cameracapture.writer")
        let handler = CameraDelegate(
            outputURL: outputURL,
            fps: min(fps, 30),
            timing: timing,
            queue: queue,
            onPreviewFrame: onPreviewFrame
        )

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(handler, queue: queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CaptureError.cannotAddOutput
        }
        session.addOutput(output)

        // 添加 input/output 后再设 preset，避免 720p 摄像头因提前锁 1080p 被 canAddInput 拒绝。
        if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        }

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

    public func stop() async throws -> Int64 {
        session?.stopRunning()
        session = nil
        if let delegate {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                delegate.finish {
                    cont.resume()
                }
            }
            try delegate.verifyWriter()
        }
        delegate = nil
        return timing.startOffsetUs
    }

    public var startOffsetUs: Int64 {
        timing.startOffsetUs
    }
}

private final class CameraDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let outputURL: URL
    private let fps: Int
    private let timing: TrackTimingController
    private let queue: DispatchQueue
    private var writer: FragmentedMovieWriter?
    private var initError: Error?
    private let previewDownscaler = PreviewFrameDownscaler(minIntervalUs: 66_000, maxWidth: 360)
    private let onPreviewFrame: (@Sendable (CGImage) -> Void)?

    init(
        outputURL: URL,
        fps: Int,
        timing: TrackTimingController,
        queue: DispatchQueue,
        onPreviewFrame: (@Sendable (CGImage) -> Void)?
    ) {
        self.outputURL = outputURL
        self.fps = fps
        self.timing = timing
        self.queue = queue
        self.onPreviewFrame = onPreviewFrame
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard CMSampleBufferDataIsReady(sampleBuffer), initError == nil,
              let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if writer == nil {
            let width = max(2, CVPixelBufferGetWidth(pb))
            let height = max(2, CVPixelBufferGetHeight(pb))
            do {
                writer = try FragmentedMovieWriter(
                    outputURL: outputURL,
                    width: width,
                    height: height,
                    fps: fps,
                    includeAudio: false,
                    timing: timing
                )
            } catch {
                initError = error
                return
            }
        }
        writer?.appendVideo(sampleBuffer)
        if let onPreviewFrame, let image = previewDownscaler.makeImage(from: pb) {
            onPreviewFrame(image)
        }
    }

    func finish(completion: @escaping @Sendable () -> Void) {
        queue.sync {
            if let writer {
                writer.finish(completion: completion)
            } else {
                _ = timing.markFinished()
                completion()
            }
        }
    }

    func verifyWriter() throws {
        try queue.sync {
            if let initError {
                throw initError
            }
            try writer?.verifyStatus()
        }
    }
}
