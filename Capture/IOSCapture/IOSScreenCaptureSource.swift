import Foundation
import AVFoundation
import CoreMedia
import CoreMediaIO
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 通过 USB 连接的 iPhone / iPad 屏幕描述（供 UI 展示）。
public struct IOSDeviceDescriptor: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// USB iOS / iPadOS 屏幕与内录采集器（CoreMediaIO + AVFoundation）。
public actor IOSScreenCaptureSource {

    public enum CaptureError: Error, Sendable {
        case deviceNotFound(String)
        case cannotCreateInput(String)
        case cannotAddOutput
        case alreadyRunning
    }

    private var session: AVCaptureSession?
    private var delegate: SampleDelegate?
    private let timing: TrackTimingController

    public init(sessionStartHostUs: Int64) {
        self.timing = TrackTimingController(sessionStartHostUs: sessionStartHostUs)
    }

    /// 按 pitfalls.md 顺序：先开启 CoreMediaIO 屏幕采集设备可见性，再枚举连接并已信任此电脑的 iOS 设备。
    public static func enableScreenCaptureVisibility() {
        var property = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var allow: UInt32 = 1
        let size = UInt32(MemoryLayout<UInt32>.size)
        _ = CMIOObjectSetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &property,
            0,
            nil,
            size,
            &allow
        )
    }

    /// 枚举当前可用的 USB iOS 屏幕采集设备（仅 `.external` + `.muxed`，排除无线连续互通摄像头）。
    public static func availableDevices() -> [IOSDeviceDescriptor] {
        enableScreenCaptureVisibility()
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .muxed,
            position: .unspecified
        )
        let filtered = discovery.devices.filter { device in
            guard device.hasMediaType(.muxed) else { return false }
            let name = device.localizedName.lowercased()
            return name.contains("iphone")
                || name.contains("ipad")
                || device.modelID.lowercased().contains("ios")
        }

        var seen = Set<String>()
        var result: [IOSDeviceDescriptor] = []
        for dev in filtered where seen.insert(dev.uniqueID).inserted {
            result.append(IOSDeviceDescriptor(id: dev.uniqueID, name: dev.localizedName))
        }
        return result
    }

    public func start(deviceID: String, outputURL: URL, fps: Int) throws {
        guard session == nil else { throw CaptureError.alreadyRunning }
        Self.enableScreenCaptureVisibility()
        guard let device = AVCaptureDevice(uniqueID: deviceID) else {
            throw CaptureError.deviceNotFound(deviceID)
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
            throw CaptureError.cannotCreateInput("无法将 iOS 设备加入采集会话")
        }
        session.addInput(input)

        let hasAudio = device.hasMediaType(.audio) || device.hasMediaType(.muxed)
        let queue = DispatchQueue(label: "local.focuscut.ioscapture.writer")
        let handler = SampleDelegate(
            outputURL: outputURL,
            fps: fps,
            includeAudio: hasAudio,
            timing: timing,
            queue: queue
        )

        let videoOutput = AVCaptureVideoDataOutput()
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = false
        videoOutput.setSampleBufferDelegate(handler, queue: queue)
        guard session.canAddOutput(videoOutput) else {
            session.commitConfiguration()
            throw CaptureError.cannotAddOutput
        }
        session.addOutput(videoOutput)

        if hasAudio {
            let audioOutput = AVCaptureAudioDataOutput()
            audioOutput.setSampleBufferDelegate(handler, queue: queue)
            if session.canAddOutput(audioOutput) {
                session.addOutput(audioOutput)
            }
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

private final class SampleDelegate: NSObject,
    AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate {

    private let outputURL: URL
    private let fps: Int
    private let includeAudio: Bool
    private let timing: TrackTimingController
    private let queue: DispatchQueue
    private var writer: FragmentedMovieWriter?
    private var initError: Error?

    init(
        outputURL: URL,
        fps: Int,
        includeAudio: Bool,
        timing: TrackTimingController,
        queue: DispatchQueue
    ) {
        self.outputURL = outputURL
        self.fps = fps
        self.includeAudio = includeAudio
        self.timing = timing
        self.queue = queue
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard CMSampleBufferDataIsReady(sampleBuffer), initError == nil else { return }
        if output is AVCaptureVideoDataOutput {
            guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            if writer == nil {
                // 从首帧真实像素尺寸创建写入器，避免 .muxed 读出 0x0 或横屏被强行拉伸变形。
                let width = max(2, CVPixelBufferGetWidth(pb))
                let height = max(2, CVPixelBufferGetHeight(pb))
                do {
                    writer = try FragmentedMovieWriter(
                        outputURL: outputURL,
                        width: width,
                        height: height,
                        fps: fps,
                        includeAudio: includeAudio,
                        timing: timing
                    )
                } catch {
                    initError = error
                    return
                }
            }
            writer?.appendVideo(sampleBuffer)
        } else {
            writer?.appendAudio(sampleBuffer)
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
