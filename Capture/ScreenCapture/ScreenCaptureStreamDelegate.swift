import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreGraphics
import os

/// ScreenCaptureKit 串行队列独占的流输出代理，负责过滤无像素状态帧并驱动 `FragmentedMovieWriter`。
final class ScreenCaptureStreamDelegate: NSObject, SCStreamOutput, SCStreamDelegate {
    private static let logger = Logger(subsystem: "local.focuscut.capture", category: "ScreenCaptureSource")

    private let writer: FragmentedMovieWriter
    private let queue: DispatchQueue
    private let previewDownscaler = PreviewFrameDownscaler(minIntervalUs: 200_000, maxWidth: 480)
    private let onPreviewFrame: (@Sendable (CGImage) -> Void)?

    init(
        writer: FragmentedMovieWriter,
        queue: DispatchQueue,
        onPreviewFrame: (@Sendable (CGImage) -> Void)?
    ) {
        self.writer = writer
        self.queue = queue
        self.onPreviewFrame = onPreviewFrame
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
                  let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                return
            }
            writer.appendVideo(sampleBuffer)
            if let onPreviewFrame, let image = previewDownscaler.makeImage(from: pb) {
                onPreviewFrame(image)
            }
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
