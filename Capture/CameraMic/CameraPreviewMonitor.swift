import Foundation
import AVFoundation
import CoreMedia
import CoreGraphics

/// 录前待命期间的轻量级摄像头实时预监会话（与正式录制 `CameraCaptureSource` 互斥，开录前先行停止释放硬件）。
public actor CameraPreviewMonitor {

    private var session: AVCaptureSession?
    private var delegate: PreviewDelegate?
    private var activeDeviceID: String?

    public init() {}

    public func start(
        deviceID: String?,
        onFrame: @escaping @Sendable (CGImage) -> Void
    ) throws {
        if session != nil && activeDeviceID == deviceID {
            return
        }
        stop()

        let device: AVCaptureDevice?
        if let deviceID {
            device = AVCaptureDevice(uniqueID: deviceID)
        } else {
            device = AVCaptureDevice.default(for: .video)
        }
        guard let device else {
            throw CameraCaptureSource.CaptureError.deviceNotFound(deviceID ?? "默认摄像头")
        }

        let newSession = AVCaptureSession()
        newSession.beginConfiguration()

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            newSession.commitConfiguration()
            throw CameraCaptureSource.CaptureError.cannotCreateInput(error.localizedDescription)
        }
        guard newSession.canAddInput(input) else {
            newSession.commitConfiguration()
            throw CameraCaptureSource.CaptureError.cannotCreateInput("无法添加摄像头预监输入")
        }
        newSession.addInput(input)

        let queue = DispatchQueue(label: "local.focuscut.camerapreview.queue")
        let handler = PreviewDelegate(onFrame: onFrame)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(handler, queue: queue)
        guard newSession.canAddOutput(output) else {
            newSession.commitConfiguration()
            throw CameraCaptureSource.CaptureError.cannotAddOutput
        }
        newSession.addOutput(output)

        if newSession.canSetSessionPreset(.hd1280x720) {
            newSession.sessionPreset = .hd1280x720
        } else if newSession.canSetSessionPreset(.vga640x480) {
            newSession.sessionPreset = .vga640x480
        }

        newSession.commitConfiguration()
        self.delegate = handler
        self.session = newSession
        self.activeDeviceID = deviceID
        newSession.startRunning()
    }

    public func stop() {
        session?.stopRunning()
        session = nil
        delegate = nil
        activeDeviceID = nil
    }
}

private final class PreviewDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let downscaler = PreviewFrameDownscaler(minIntervalUs: 66_000, maxWidth: 360)
    private let onFrame: @Sendable (CGImage) -> Void

    init(onFrame: @escaping @Sendable (CGImage) -> Void) {
        self.onFrame = onFrame
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let pb = CMSampleBufferGetImageBuffer(sampleBuffer),
              let image = downscaler.makeImage(from: pb) else {
            return
        }
        onFrame(image)
    }
}
