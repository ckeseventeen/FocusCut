import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 单帧全图层合成渲染器（壁纸 + 留白/圆角/阴影 + 弹簧缩放 + 光标波纹 + iOS 套壳 + 人像 + 快捷键角标）。
///
/// 供离线导出（MP4 / GIF）与实时编辑台预览共享，确保「预览与导出像素级一致」。
public enum FrameCanvasRenderer {

    /// 渲染给定源时间 `sourceUs` 处的合成帧 `CGImage`。
    public static func renderFrame(
        sourceUs: Int64,
        outputSize: CGSize,
        project: Project,
        timeline: Timeline,
        screenImage: CGImage?,
        iosImage: CGImage? = nil,
        cameraImage: CGImage? = nil,
        wallpaperImage: CGImage? = nil,
        events: [MouseEvent] = [],
        smoothedCursorSamples: [CursorSample]? = nil,
        portraitQuality: PortraitSegmenter.Quality = .preview,
        context: CIContext,
        backdropCache: FrameBackdropCache? = nil,
        redactions: [RedactionRegion] = [],
        subtitleText: String? = nil,
        chapters: [VideoChapter] = [],
        disableZoom: Bool = false
    ) -> CGImage? {
        let width = max(2, Int(outputSize.width.rounded()))
        let height = max(2, Int(outputSize.height.rounded()))
        guard let cg = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        drawScene(
            into: cg,
            sourceUs: sourceUs,
            outputSize: CGSize(width: width, height: height),
            project: project,
            timeline: timeline,
            screenImage: screenImage,
            iosImage: iosImage,
            cameraImage: cameraImage,
            wallpaperImage: wallpaperImage,
            events: events,
            smoothedCursorSamples: smoothedCursorSamples,
            portraitQuality: portraitQuality,
            context: context,
            backdropCache: backdropCache,
            redactions: redactions,
            subtitleText: subtitleText,
            chapters: chapters,
            disableZoom: disableZoom
        )
        return cg.makeImage()
    }

    /// 零中间拷贝直接将合成帧绘制到 BGRA `CVPixelBuffer`（用于 VideoToolbox 高速导出）。
    public static func render(
        into pixelBuffer: CVPixelBuffer,
        sourceUs: Int64,
        outputSize: CGSize,
        project: Project,
        timeline: Timeline,
        screenImage: CGImage?,
        iosImage: CGImage? = nil,
        cameraImage: CGImage? = nil,
        wallpaperImage: CGImage? = nil,
        events: [MouseEvent] = [],
        smoothedCursorSamples: [CursorSample]? = nil,
        portraitQuality: PortraitSegmenter.Quality = .exportAccurate,
        context: CIContext,
        backdropCache: FrameBackdropCache? = nil,
        redactions: [RedactionRegion] = [],
        subtitleText: String? = nil,
        chapters: [VideoChapter] = [],
        disableZoom: Bool = false
    ) -> Bool {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let cg = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else { return false }

        drawScene(
            into: cg,
            sourceUs: sourceUs,
            outputSize: CGSize(width: width, height: height),
            project: project,
            timeline: timeline,
            screenImage: screenImage,
            iosImage: iosImage,
            cameraImage: cameraImage,
            wallpaperImage: wallpaperImage,
            events: events,
            smoothedCursorSamples: smoothedCursorSamples,
            portraitQuality: portraitQuality,
            context: context,
            backdropCache: backdropCache,
            redactions: redactions,
            subtitleText: subtitleText,
            chapters: chapters,
            disableZoom: disableZoom
        )
        return true
    }

    private static func drawScene(
        into cg: CGContext,
        sourceUs: Int64,
        outputSize: CGSize,
        project: Project,
        timeline: Timeline,
        screenImage: CGImage?,
        iosImage: CGImage?,
        cameraImage: CGImage?,
        wallpaperImage: CGImage?,
        events: [MouseEvent],
        smoothedCursorSamples: [CursorSample]?,
        portraitQuality: PortraitSegmenter.Quality,
        context: CIContext,
        backdropCache: FrameBackdropCache?,
        redactions: [RedactionRegion],
        subtitleText: String?,
        chapters: [VideoChapter],
        disableZoom: Bool
    ) {
        cg.translateBy(x: 0, y: outputSize.height)
        cg.scaleBy(x: 1, y: -1)

        let activeSegment = timeline.segments.first { $0.range.contains(sourceUs) }
        let layout = activeSegment?.layout ?? .macWithPip

        let heightScale = outputSize.height / CGFloat(max(1, project.canvas.height))
        let padding = max(0, CGFloat(project.style.paddingPx) * heightScale)
        let cornerRadius = max(0, CGFloat(project.style.cornerRadiusPx) * heightScale)
        let zoom = disableZoom
            ? EvaluatedZoom(scale: 1.0, target: TargetPoint(x: 0.5, y: 0.5))
            : ZoomEvaluator.evaluate(atUs: sourceUs, zooms: timeline.zooms)

        let rawContentRect = CGRect(
            x: padding,
            y: padding,
            width: max(4, outputSize.width - padding * 2),
            height: max(4, outputSize.height - padding * 2)
        )

        let primaryImage: CGImage?
        let contentRect: CGRect
        if layout == .iosShowcase {
            primaryImage = iosImage ?? screenImage
            let iosAspect = primaryImage.map { CGFloat($0.width) / CGFloat(max(1, $0.height)) } ?? (9.0 / 19.5)
            let h = rawContentRect.height
            let w = min(rawContentRect.width, h * iosAspect)
            contentRect = CGRect(x: (outputSize.width - w) * 0.5, y: rawContentRect.minY, width: w, height: h)
        } else {
            primaryImage = screenImage
            if let primaryImage, primaryImage.width > 0, primaryImage.height > 0 {
                contentRect = aspectFitRect(
                    imageSize: CGSize(width: primaryImage.width, height: primaryImage.height),
                    in: rawContentRect
                )
            } else {
                contentRect = rawContentRect
            }
        }

        let safeCornerRadius = min(cornerRadius, min(contentRect.width, contentRect.height) * 0.5)

        if let backdrop = backdropCache?.backdrop(
            size: outputSize,
            style: project.style,
            contentRect: contentRect,
            cornerRadius: safeCornerRadius,
            wallpaperImage: wallpaperImage
        ) {
            FrameCanvasPrimitives.drawCGImageFlipped(backdrop, in: CGRect(origin: .zero, size: outputSize), cg: cg)
        } else {
            FrameCanvasPrimitives.drawWallpaper(
                named: project.style.wallpaper,
                image: wallpaperImage,
                in: cg,
                size: outputSize
            )
            FrameCanvasPrimitives.drawShadow(around: contentRect, cornerRadius: safeCornerRadius, in: cg)
        }

        cg.saveGState()
        cg.addPath(FrameCanvasPrimitives.clampedRoundedRectPath(contentRect, radius: safeCornerRadius))
        cg.clip()

        let zoomedRect = applyZoom(zoom, to: contentRect)
        let hasVisualTrack = project.tracks.contains {
            $0.type == .macScreen || $0.type == .iosScreen || $0.type == .camera
        }
        if let primaryImage {
            FrameCanvasPrimitives.drawCGImageFlipped(primaryImage, in: zoomedRect, cg: cg)
        } else if !hasVisualTrack {
            FrameCanvasPrimitives.drawAudioOnlyCard(in: zoomedRect, sourceUs: sourceUs, cg: cg)
        } else {
            FrameCanvasPrimitives.drawSyntheticCodeScreen(in: zoomedRect, cg: cg, isIOS: layout == .iosShowcase)
        }

        if !redactions.isEmpty {
            FrameCanvasOverlays.drawRedactions(
                redactions,
                sourceUs: sourceUs,
                primaryImage: primaryImage,
                zoomedRect: zoomedRect,
                context: context,
                in: cg
            )
        }

        let cursorState = CursorSmoother.state(
            atUs: sourceUs,
            events: events,
            precomputedSamples: smoothedCursorSamples,
            idleFadeEnabled: project.style.cursorIdleFadeEnabled
        )
        if project.style.cursorEnabled, layout == .macWithPip, let cursorState {
            let cx = zoomedRect.minX + CGFloat(cursorState.x) * zoomedRect.width
            let cy = zoomedRect.minY + CGFloat(cursorState.y) * zoomedRect.height
            if project.style.clickEffectEnabled, let progress = cursorState.clickRippleProgress {
                FrameCanvasPrimitives.drawClickRipple(
                    at: CGPoint(x: cx, y: cy),
                    progress: progress,
                    baseHeight: outputSize.height,
                    in: cg
                )
            }
            if cursorState.opacity > 0.01 {
                cg.saveGState()
                cg.setAlpha(CGFloat(cursorState.opacity))
                FrameCanvasPrimitives.drawCursorArrow(at: CGPoint(x: cx, y: cy), baseHeight: outputSize.height, in: cg)
                cg.restoreGState()
            }
        }
        cg.restoreGState()

        if layout == .iosShowcase && project.style.iosBezelEnabled {
            FrameCanvasPrimitives.drawIOSBezel(around: contentRect, cornerRadius: cornerRadius, in: cg)
        }

        if layout == .macWithPip && project.style.portraitMode != "off" && project.tracks.contains(where: { $0.type == .camera }) {
            let baseScale = min(
                max(project.style.portraitScale, AppConstants.portraitMinScale),
                AppConstants.portraitMaxScale
            )
            let zoomFactor: Double
            if project.style.portraitShrinkOnZoom && zoom.scale > 1.02 {
                let t = min(1.0, (zoom.scale - 1.0) / 0.5)
                zoomFactor = 1.0 - (1.0 - AppConstants.portraitZoomShrinkScale) * t
            } else {
                zoomFactor = 1.0
            }
            let clampedScale = max(AppConstants.portraitMinScale * 0.7, baseScale * zoomFactor)
            let portraitHeight = max(24, (outputSize.height * clampedScale).rounded())
            let isCircle = project.style.portraitShape == "circle"
            let portraitWidth = isCircle ? portraitHeight : min(outputSize.width * 0.85, (portraitHeight * 4.0 / 3.0).rounded())
            let margin = outputSize.height * 0.055
            let pRect = portraitRect(
                corner: project.style.portraitCorner,
                size: CGSize(width: portraitWidth, height: portraitHeight),
                margin: margin,
                outputSize: outputSize
            )
            cg.saveGState()
            cg.setShadow(
                offset: CGSize(width: 0, height: -outputSize.height * 0.01),
                blur: outputSize.height * 0.028,
                color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
            )
            if let cameraImage,
               let portraitCG = PortraitSegmenter.renderPortrait(
                cameraImage: cameraImage,
                mode: project.style.portraitMode,
                shape: project.style.portraitShape,
                mirrored: project.style.portraitMirrored,
                quality: portraitQuality,
                targetSize: pRect.size,
                context: context
               ) {
                FrameCanvasPrimitives.drawCGImageFlipped(portraitCG, in: pRect, cg: cg)
            } else {
                FrameCanvasPrimitives.drawPlaceholderPortrait(in: pRect, cg: cg)
            }
            cg.restoreGState()
        }

        let hasKeystroke = project.style.keystrokeOverlayEnabled && cursorState?.activeKeystroke != nil
        if let combo = cursorState?.activeKeystroke, project.style.keystrokeOverlayEnabled {
            FrameCanvasPrimitives.drawKeystrokePill(combo: combo, canvasSize: outputSize, in: cg)
        }
        if project.style.subtitlesBurnEnabled, let subtitleText, !subtitleText.isEmpty {
            FrameCanvasOverlays.drawSubtitleBanner(
                text: subtitleText,
                canvasSize: outputSize,
                hasKeystrokePill: hasKeystroke,
                in: cg
            )
        }
        if project.style.chapterBarEnabled, !chapters.isEmpty {
            ChapterProgressOverlay.draw(
                chapters: chapters,
                sourceUs: sourceUs,
                timeline: timeline,
                canvasSize: outputSize,
                in: cg
            )
        }
    }

    private static func portraitRect(
        corner: String,
        size: CGSize,
        margin: CGFloat,
        outputSize: CGSize
    ) -> CGRect {
        let rightX = max(margin, outputSize.width - size.width - margin)
        let centerY = max(margin, (outputSize.height - size.height) * 0.5)
        let bottomY = max(margin, outputSize.height - size.height - margin)
        switch corner {
        case "top_left":
            return CGRect(x: margin, y: margin, width: size.width, height: size.height)
        case "top_right":
            return CGRect(x: rightX, y: margin, width: size.width, height: size.height)
        case "center_left":
            return CGRect(x: margin, y: centerY, width: size.width, height: size.height)
        case "center_right":
            return CGRect(x: rightX, y: centerY, width: size.width, height: size.height)
        case "bottom_left":
            return CGRect(x: margin, y: bottomY, width: size.width, height: size.height)
        default:
            return CGRect(x: rightX, y: bottomY, width: size.width, height: size.height)
        }
    }

    private static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        let imgAspect = imageSize.width / max(1, imageSize.height)
        let boxAspect = bounds.width / max(1, bounds.height)
        guard abs(imgAspect - boxAspect) > 0.01 else { return bounds }
        let fitW: CGFloat
        let fitH: CGFloat
        if imgAspect > boxAspect {
            fitW = bounds.width
            fitH = fitW / imgAspect
        } else {
            fitH = bounds.height
            fitW = fitH * imgAspect
        }
        return CGRect(
            x: bounds.midX - fitW * 0.5,
            y: bounds.midY - fitH * 0.5,
            width: fitW,
            height: fitH
        )
    }

    private static func applyZoom(_ zoom: EvaluatedZoom, to rect: CGRect) -> CGRect {
        let s = CGFloat(max(1.0, zoom.scale))
        let anchorX = rect.minX + CGFloat(zoom.target.x) * rect.width
        let anchorY = rect.minY + CGFloat(zoom.target.y) * rect.height
        return CGRect(
            x: anchorX - (anchorX - rect.minX) * s,
            y: anchorY - (anchorY - rect.minY) * s,
            width: rect.width * s,
            height: rect.height * s
        )
    }
}
