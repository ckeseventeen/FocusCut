import Foundation
import AVFoundation
import CoreImage
import CoreGraphics
import CoreMedia
import CoreVideo
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 顺序读取本地视频轨像素帧，并应用 `preferredTransform` 与 `startOffsetUs` 补偿音画对齐。
public final class SequentialVideoFrameCursor {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let startOffsetUs: Int64
    private let ciTransform: CGAffineTransform
    private var currentFrame: (ptsUs: Int64, image: CGImage)?
    private var nextFrame: (ptsUs: Int64, image: CGImage)?
    private var exhausted = false

    public static func create(url: URL, startOffsetUs: Int64) async throws -> SequentialVideoFrameCursor {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw VideoExportError.cannotCreateWriter("找不到视频轨道")
        }
        let preferredTransform = try await track.load(.preferredTransform)
        return try SequentialVideoFrameCursor(
            asset: asset,
            track: track,
            startOffsetUs: startOffsetUs,
            preferredTransform: preferredTransform
        )
    }

    private init(
        asset: AVURLAsset,
        track: AVAssetTrack,
        startOffsetUs: Int64,
        preferredTransform: CGAffineTransform
    ) throws {
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VideoExportError.cannotCreateWriter("无法附加视频解码输出")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw VideoExportError.writerFailed(reader.error?.localizedDescription ?? "无法启动视频解码器")
        }
        self.reader = reader
        self.output = output
        self.startOffsetUs = startOffsetUs
        // 将 AVFoundation Y-down preferredTransform 转为 CoreImage Y-up 旋转/镜像矩阵。
        self.ciTransform = preferredTransform.isIdentity
            ? .identity
            : CGAffineTransform(
                a: preferredTransform.a,
                b: -preferredTransform.b,
                c: -preferredTransform.c,
                d: preferredTransform.d,
                tx: 0,
                ty: 0
            )
    }

    deinit {
        if reader.status == .reading {
            reader.cancelReading()
        }
    }

    public func image(atSourceUs sourceUs: Int64, context: CIContext) throws -> CGImage? {
        let mediaTargetUs = sourceUs - startOffsetUs
        guard mediaTargetUs >= 0 else { return nil }

        if currentFrame == nil && !exhausted {
            currentFrame = try pullNext(context: context)
            nextFrame = try pullNext(context: context)
        }

        while let next = nextFrame, next.ptsUs <= mediaTargetUs {
            currentFrame = next
            nextFrame = try pullNext(context: context)
        }
        return currentFrame?.image
    }

    private func pullNext(context: CIContext) throws -> (Int64, CGImage)? {
        guard !exhausted else { return nil }

        while reader.status == .reading {
            guard let sb = output.copyNextSampleBuffer() else {
                break
            }
            // 跳过无图像缓冲的同步/元数据样本，避免永久冻结在上一帧。
            guard let pb = CMSampleBufferGetImageBuffer(sb) else {
                continue
            }
            var ci = CIImage(cvPixelBuffer: pb)
            if !ciTransform.isIdentity {
                ci = ci.transformed(by: ciTransform)
                ci = ci.transformed(by: CGAffineTransform(
                    translationX: -ci.extent.minX,
                    y: -ci.extent.minY
                ))
            }
            guard let cg = context.createCGImage(ci, from: ci.extent) else {
                continue
            }
            let pts = CMTimeConvertScale(
                CMSampleBufferGetPresentationTimeStamp(sb),
                timescale: 1_000_000,
                method: .default
            ).value
            return (pts, cg)
        }

        exhausted = true
        if reader.status == .failed {
            throw VideoExportError.writerFailed(reader.error?.localizedDescription ?? "解码视频帧失败")
        }
        return nil
    }
}
