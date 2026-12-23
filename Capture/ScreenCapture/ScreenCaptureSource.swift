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

    private enum SessionState {
        case idle
        case starting
        case running(ActiveSession)
    }

    private struct ActiveSession: Sendable {
        let stopSignal: @Sendable () -> Void
        let finishedTask: Task<Result<Void, Error>, Never>
    }

    private final class StopGate: Sendable {
        private struct State: Sendable {
            var stopped = false
            var continuation: CheckedContinuation<Void, Never>?
        }
        private let lock = OSAllocatedUnfairLock(initialState: State())

        func wait() async {
            await withCheckedContinuation { continuation in
                let ready = lock.withLock { state -> Bool in
                    if state.stopped { return true }
                    state.continuation = continuation
                    return false
                }
                if ready { continuation.resume() }
            }
        }

        func signal() {
            let cont = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                state.stopped = true
                defer { state.continuation = nil }
                return state.continuation
            }
            cont?.resume()
        }
    }

    private var sessionState: SessionState = .idle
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

    /// 截取单帧屏幕缩略图用于录前待命预览（仅取低分辨率缩略帧，失败返回 nil）。
    public static func capturePreviewSnapshot(
        scope: CaptureScope,
        excludedWindowIDs: [UInt32]
    ) async -> CGImage? {
        guard CapturePermissions.status(of: .screenRecording) == .granted else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let resolved = try resolveFilter(scope: scope, excludedWindowIDs: excludedWindowIDs, in: content)
            let config = SCStreamConfiguration()
            let aspect = Double(resolved.targetWidth) / Double(max(1, resolved.targetHeight))
            let previewW = min(640, max(160, resolved.targetWidth))
            let previewH = max(90, Int((Double(previewW) / max(0.2, aspect)).rounded()))
            config.width = previewW - (previewW % 2)
            config.height = previewH - (previewH % 2)
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.showsCursor = true
            config.capturesAudio = false
            if let sourceRect = resolved.sourceRect {
                config.sourceRect = sourceRect
            }
            return try await SCScreenshotManager.captureImage(contentFilter: resolved.filter, configuration: config)
        } catch {
            return nil
        }
    }

    public func start(
        outputURL: URL,
        configuration: CaptureConfiguration,
        onPreviewFrame: (@Sendable (CGImage) -> Void)? = nil
    ) async throws -> CGRect {
        guard case .idle = sessionState else { throw CaptureError.alreadyRunning }
        sessionState = .starting
        do {
            let (captureRect, session) = try await Self.startSession(
                outputURL: outputURL,
                configuration: configuration,
                timing: timing,
                onPreviewFrame: onPreviewFrame
            )
            sessionState = .running(session)
            return captureRect
        } catch {
            sessionState = .idle
            throw error
        }
    }

    nonisolated private static func startSession(
        outputURL: URL,
        configuration: CaptureConfiguration,
        timing: TrackTimingController,
        onPreviewFrame: (@Sendable (CGImage) -> Void)?
    ) async throws -> (CGRect, ActiveSession) {
        let gate = StopGate()
        var finishedTask: Task<Result<Void, Error>, Never>?
        let captureRect = try await withCheckedThrowingContinuation { (startCont: CheckedContinuation<CGRect, Error>) in
            finishedTask = Task.detached {
                var didResumeStart = false
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    let resolved = try resolveFilter(
                        scope: configuration.scope,
                        excludedWindowIDs: configuration.excludedWindowIDs,
                        in: content,
                        maxCanvas: configuration.canvas
                    )

                    let streamConfig = SCStreamConfiguration()
                    streamConfig.width = max(2, resolved.targetWidth - (resolved.targetWidth % 2))
                    streamConfig.height = max(2, resolved.targetHeight - (resolved.targetHeight % 2))
                    streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, configuration.canvas.fps)))
                    streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
                    streamConfig.showsCursor = !configuration.hideSystemCursor
                    streamConfig.capturesAudio = configuration.captureSystemAudio
                    streamConfig.excludesCurrentProcessAudio = true
                    streamConfig.sampleRate = AppConstants.defaultAudioSampleRate
                    streamConfig.channelCount = 2
                    if let streamSourceRect = resolved.sourceRect {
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
                    let handler = ScreenCaptureStreamDelegate(writer: movieWriter, queue: queue, onPreviewFrame: onPreviewFrame)
                    let scStream = SCStream(filter: resolved.filter, configuration: streamConfig, delegate: handler)

                    try scStream.addStreamOutput(handler, type: .screen, sampleHandlerQueue: queue)
                    if configuration.captureSystemAudio {
                        try scStream.addStreamOutput(handler, type: .audio, sampleHandlerQueue: queue)
                    }

                    try await scStream.startCapture()
                    didResumeStart = true
                    startCont.resume(returning: resolved.captureRect)

                    await gate.wait()

                    var stopError: Error?
                    do {
                        try await scStream.stopCapture()
                    } catch {
                        stopError = error
                    }
                    await withCheckedContinuation { (finishCont: CheckedContinuation<Void, Never>) in
                        handler.finish {
                            finishCont.resume()
                        }
                    }
                    try handler.verifyWriter()
                    if let stopError {
                        throw stopError
                    }
                    return .success(())
                } catch {
                    if !didResumeStart {
                        startCont.resume(throwing: error)
                    }
                    return .failure(error)
                }
            }
        }

        let session = ActiveSession(
            stopSignal: { gate.signal() },
            finishedTask: finishedTask ?? Task { .success(()) }
        )
        return (captureRect, session)
    }

    private struct ResolvedFilter {
        let filter: SCContentFilter
        let targetWidth: Int
        let targetHeight: Int
        let captureRect: CGRect
        let sourceRect: CGRect?
    }

    private static func resolveFilter(
        scope: CaptureScope,
        excludedWindowIDs: [UInt32],
        in content: SCShareableContent,
        maxCanvas: Canvas? = nil
    ) throws -> ResolvedFilter {
        let excludedIDSet = Set(excludedWindowIDs)
        let exceptedWindows = content.windows.filter { excludedIDSet.contains($0.windowID) }

        switch scope {
        case .fullDisplay(let displayID):
            let display = displayID.flatMap { id in content.displays.first { $0.displayID == id } }
                ?? content.displays.first
            guard let display else { throw CaptureError.noDisplayAvailable }
            let filter = SCContentFilter(display: display, excludingWindows: exceptedWindows)
            let rawW = Double(max(1, display.width * 2))
            let rawH = Double(max(1, display.height * 2))
            let scale: Double
            if let maxCanvas {
                scale = min(1.0, min(Double(maxCanvas.width) / rawW, Double(maxCanvas.height) / rawH))
            } else {
                scale = 1.0
            }
            return ResolvedFilter(
                filter: filter,
                targetWidth: max(2, Int((rawW * scale).rounded())),
                targetHeight: max(2, Int((rawH * scale).rounded())),
                captureRect: display.frame,
                sourceRect: nil
            )

        case .window(let windowID, _):
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw CaptureError.windowNotFound(windowID)
            }
            return ResolvedFilter(
                filter: SCContentFilter(desktopIndependentWindow: window),
                targetWidth: max(2, Int(window.frame.width * 2)),
                targetHeight: max(2, Int(window.frame.height * 2)),
                captureRect: window.frame,
                sourceRect: nil
            )

        case .region(let x, let y, let w, let h):
            guard let display = content.displays.first else { throw CaptureError.noDisplayAvailable }
            let filter = SCContentFilter(display: display, excludingWindows: exceptedWindows)
            let clampedX = min(max(0, x), 0.95)
            let clampedY = min(max(0, y), 0.95)
            let clampedW = min(max(0.05, w), 1.0 - clampedX)
            let clampedH = min(max(0.05, h), 1.0 - clampedY)
            let localRect = CGRect(
                x: CGFloat(display.width) * clampedX,
                y: CGFloat(display.height) * clampedY,
                width: CGFloat(display.width) * clampedW,
                height: CGFloat(display.height) * clampedH
            )
            return ResolvedFilter(
                filter: filter,
                targetWidth: max(2, Int(Double(display.width) * clampedW * 2)),
                targetHeight: max(2, Int(Double(display.height) * clampedH * 2)),
                captureRect: localRect.offsetBy(dx: display.frame.minX, dy: display.frame.minY),
                sourceRect: localRect
            )
        }
    }

    public func pause() {
        timing.pause()
    }

    public func resume() {
        timing.resume()
    }

    public func stop() async throws -> Int64 {
        if case .running(let session) = sessionState {
            sessionState = .idle
            session.stopSignal()
            let result = await session.finishedTask.value
            try result.get()
        } else {
            sessionState = .idle
        }
        return timing.startOffsetUs
    }

    public var startOffsetUs: Int64 {
        timing.startOffsetUs
    }
}
