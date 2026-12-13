import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreGraphics
import os
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 可选的 Mac 显示器摘要（供 UI 展示，不包含任何 ScreenCaptureKit 类型）。
public struct DisplayDescriptor: Identifiable, Equatable, Sendable {
    public let id: UInt32
    public let width: Int
    public let height: Int
    public let title: String

    public init(id: UInt32, width: Int, height: Int, title: String) {
        self.id = id
        self.width = width
        self.height = height
        self.title = title
    }
}

/// 可选或可排除的窗口摘要（供 UI 展示，不包含任何 ScreenCaptureKit 类型）。
public struct WindowDescriptor: Identifiable, Equatable, Sendable {
    public let id: UInt32
    public let title: String
    public let appName: String
    public let bundleID: String?

    public init(id: UInt32, title: String, appName: String, bundleID: String?) {
        self.id = id
        self.title = title
        self.appName = appName
        self.bundleID = bundleID
    }
}

/// 枚举可录制内容时返回的快照。
public struct ShareableCatalog: Equatable, Sendable {
    public let displays: [DisplayDescriptor]
    public let windows: [WindowDescriptor]

    public init(displays: [DisplayDescriptor], windows: [WindowDescriptor]) {
        self.displays = displays
        self.windows = windows
    }
}

/// Mac 屏幕 + 免驱动系统内录采集器（ScreenCaptureKit）。
public actor ScreenCaptureSource {

    public enum CaptureError: Error, Sendable {
        case noDisplayAvailable
        case windowNotFound(UInt32)
        case alreadyRunning
    }

    private var stream: SCStream?
    private var delegate: StreamDelegate?
    private let timing: TrackTimingController

    public init(sessionStartHostUs: Int64) {
        self.timing = TrackTimingController(sessionStartHostUs: sessionStartHostUs)
    }

    /// 枚举当前可用的显示器与窗口（用于单窗口选择及排除密码管理器等敏感窗口）。
    public static func availableCatalog() async throws -> ShareableCatalog {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displays = content.displays.enumerated().map { idx, display in
            DisplayDescriptor(
                id: display.displayID,
                width: display.width,
                height: display.height,
                title: "显示器 \(idx + 1)（\(display.width)×\(display.height)）"
            )
        }
        let windows = content.windows
            .filter { ($0.title ?? "").isEmpty == false && $0.frame.width > 80 && $0.frame.height > 80 }
            .map { window in
                WindowDescriptor(
                    id: window.windowID,
                    title: window.title ?? "未命名窗口",
                    appName: window.owningApplication?.applicationName ?? "未知应用",
                    bundleID: window.owningApplication?.bundleIdentifier
                )
            }
        return ShareableCatalog(displays: displays, windows: windows)
    }

    public func start(
        outputURL: URL,
        configuration: CaptureConfiguration
    ) async throws -> CGRect {
        guard stream == nil else { throw CaptureError.alreadyRunning }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let excludedIDSet = Set(configuration.excludedWindowIDs)
        let exceptedWindows = content.windows.filter { excludedIDSet.contains($0.windowID) }

        let filter: SCContentFilter
        let targetWidth: Int
        let targetHeight: Int
        let captureRect: CGRect
        var streamSourceRect: CGRect?

        switch configuration.scope {
        case .fullDisplay(let displayID):
            let display = displayID.flatMap { id in content.displays.first { $0.displayID == id } }
                ?? content.displays.first
            guard let display else { throw CaptureError.noDisplayAvailable }
            filter = SCContentFilter(display: display, excludingWindows: exceptedWindows)
            // 等比缩放到画布上限内，避免非 16:9 Retina 屏出现左右黑边导致光标/缩放错位。
            let rawW = Double(max(1, display.width * 2))
            let rawH = Double(max(1, display.height * 2))
            let scale = min(
                1.0,
                min(Double(configuration.canvas.width) / rawW, Double(configuration.canvas.height) / rawH)
            )
            targetWidth = max(2, Int((rawW * scale).rounded()))
            targetHeight = max(2, Int((rawH * scale).rounded()))
            captureRect = display.frame

        case .window(let windowID, _):
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw CaptureError.windowNotFound(windowID)
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            targetWidth = max(2, Int(window.frame.width * 2))
            targetHeight = max(2, Int(window.frame.height * 2))
            captureRect = window.frame

        case .region(let x, let y, let w, let h):
            guard let display = content.displays.first else { throw CaptureError.noDisplayAvailable }
            filter = SCContentFilter(display: display, excludingWindows: exceptedWindows)
            let clampedX = min(max(0, x), 0.95)
            let clampedY = min(max(0, y), 0.95)
            let clampedW = min(max(0.05, w), 1.0 - clampedX)
            let clampedH = min(max(0.05, h), 1.0 - clampedY)
            targetWidth = max(2, Int(Double(display.width) * clampedW * 2))
            targetHeight = max(2, Int(Double(display.height) * clampedH * 2))
            let localRect = CGRect(
                x: CGFloat(display.width) * clampedX,
                y: CGFloat(display.height) * clampedY,
                width: CGFloat(display.width) * clampedW,
                height: CGFloat(display.height) * clampedH
            )
            streamSourceRect = localRect
            captureRect = localRect.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
        }

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = max(2, targetWidth - (targetWidth % 2))
        streamConfig.height = max(2, targetHeight - (targetHeight % 2))
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, configuration.canvas.fps)))
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
        streamConfig.showsCursor = !configuration.hideSystemCursor
        streamConfig.capturesAudio = configuration.captureSystemAudio
        streamConfig.sampleRate = AppConstants.defaultAudioSampleRate
        streamConfig.channelCount = 2
        if let streamSourceRect {
            streamConfig.sourceRect = streamSourceRect
        }

        let movieWriter = try FragmentedMovieWriter(
            outputURL: outputURL,
            width: streamConfig.width,
            height: streamConfig.height,
            fps: configuration.canvas.fps,
            includeAudio: configuration.captureSystemAudio,
            timing: timing
        )
        let queue = DispatchQueue(label: "local.focuscut.screencapture.writer")
        let handler = StreamDelegate(writer: movieWriter, queue: queue)
        let scStream = SCStream(filter: filter, configuration: streamConfig, delegate: handler)

        try scStream.addStreamOutput(handler, type: .screen, sampleHandlerQueue: queue)
        if configuration.captureSystemAudio {
            try scStream.addStreamOutput(handler, type: .audio, sampleHandlerQueue: queue)
        }

        try await scStream.startCapture()
        self.delegate = handler
        self.stream = scStream
        return captureRect
    }

    public func pause() {
        timing.pause()
    }

    public func resume() {
        timing.resume()
    }

    public func stop() async throws -> Int64 {
        var stopError: Error?
        if let stream {
            do {
                try await stream.stopCapture()
            } catch {
                stopError = error
            }
        }
        stream = nil
        if let delegate {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                delegate.finish {
                    cont.resume()
                }
            }
            defer { self.delegate = nil }
            try delegate.verifyWriter()
        }
        if let stopError {
            throw stopError
        }
        return timing.startOffsetUs
    }

    public var startOffsetUs: Int64 {
        timing.startOffsetUs
    }
}

private final class StreamDelegate: NSObject, SCStreamOutput, SCStreamDelegate {
    private static let logger = Logger(subsystem: "local.focuscut.capture", category: "ScreenCaptureSource")

    private let writer: FragmentedMovieWriter
    private let queue: DispatchQueue

    init(writer: FragmentedMovieWriter, queue: DispatchQueue) {
        self.writer = writer
        self.queue = queue
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        switch type {
        case .screen:
            // ScreenCaptureKit 在静止或启动时会发 .idle/.blank/.started 等无图像状态帧，必须过滤。
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let rawStatus = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus),
                  status == .complete,
                  CMSampleBufferGetImageBuffer(sampleBuffer) != nil else {
                return
            }
            writer.appendVideo(sampleBuffer)
        case .audio:
            writer.appendAudio(sampleBuffer)
        case .microphone:
            break
        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let message = error.localizedDescription
        Self.logger.error("ScreenCaptureKit 流异常中断：\(message, privacy: .public)")
        queue.sync {
            writer.recordExternalError("屏幕采集意外中断：\(message)")
        }
    }

    func finish(completion: @escaping @Sendable () -> Void) {
        queue.sync {
            writer.finish(completion: completion)
        }
    }

    func verifyWriter() throws {
        try queue.sync {
            try writer.verifyStatus()
        }
    }
}
