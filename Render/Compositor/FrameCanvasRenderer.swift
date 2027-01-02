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
        sourceUs: Int64, outputSize: CGSize, project: Project, timeline: Timeline,
        screenImage: CGImage?, iosImage: CGImage? = nil, cameraImage: CGImage? = nil,
        wallpaperImage: CGImage? = nil, events: [MouseEvent] = [],
        smoothedCursorSamples: [CursorSample]? = nil, cursorIndex: CursorSmoother.CursorEventIndex? = nil,
        portraitQuality: PortraitSegmenter.Quality = .preview, context: CIContext,
        backdropCache: FrameBackdropCache? = nil, portraitCache: PortraitRenderCache? = nil,
        redactions: [RedactionRegion] = [], callouts: [CalloutAnnotation] = [],
        subtitleText: String? = nil, chapters: [VideoChapter] = [], disableZoom: Bool = false
    ) -> CGImage? {
        let width = max(2, Int(outputSize.width.rounded()))
        let height = max(2, Int(outputSize.height.rounded()))
        guard let cg = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        drawScene(
            into: cg, sourceUs: sourceUs, outputSize: CGSize(width: width, height: height),
            project: project, timeline: timeline, screenImage: screenImage,
            iosImage: iosImage, cameraImage: cameraImage, wallpaperImage: wallpaperImage,
            events: events, smoothedCursorSamples: smoothedCursorSamples, cursorIndex: cursorIndex,
            portraitQuality: portraitQuality, context: context, backdropCache: backdropCache,
            portraitCache: portraitCache, redactions: redactions, callouts: callouts,
            subtitleText: subtitleText, chapters: chapters, disableZoom: disableZoom
        )
        return cg.makeImage()
    }

    /// 零中间拷贝直接将合成帧绘制到 BGRA `CVPixelBuffer`（用于 VideoToolbox 高速导出）。
    public static func render(
        into pixelBuffer: CVPixelBuffer, sourceUs: Int64, outputSize: CGSize, project: Project,
        timeline: Timeline, screenImage: CGImage?, iosImage: CGImage? = nil, cameraImage: CGImage? = nil,
        wallpaperImage: CGImage? = nil, events: [MouseEvent] = [],
        smoothedCursorSamples: [CursorSample]? = nil, cursorIndex: CursorSmoother.CursorEventIndex? = nil,
        portraitQuality: PortraitSegmenter.Quality = .exportAccurate, context: CIContext,
        backdropCache: FrameBackdropCache? = nil, portraitCache: PortraitRenderCache? = nil,
        redactions: [RedactionRegion] = [], callouts: [CalloutAnnotation] = [],
        subtitleText: String? = nil, chapters: [VideoChapter] = [], disableZoom: Bool = false
    ) -> Bool {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let cg = CGContext(
            data: baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo
        ) else { return false }

        drawScene(
            into: cg, sourceUs: sourceUs, outputSize: CGSize(width: width, height: height),
            project: project, timeline: timeline, screenImage: screenImage,
            iosImage: iosImage, cameraImage: cameraImage, wallpaperImage: wallpaperImage,
            events: events, smoothedCursorSamples: smoothedCursorSamples, cursorIndex: cursorIndex,
            portraitQuality: portraitQuality, context: context, backdropCache: backdropCache,
            portraitCache: portraitCache, redactions: redactions, callouts: callouts,
            subtitleText: subtitleText, chapters: chapters, disableZoom: disableZoom
        )
        return true
    }

    private static func drawScene(
        into cg: CGContext, sourceUs: Int64, outputSize: CGSize, project: Project, timeline: Timeline,
        screenImage: CGImage?, iosImage: CGImage?, cameraImage: CGImage?, wallpaperImage: CGImage?,
        events: [MouseEvent], smoothedCursorSamples: [CursorSample]?,
        cursorIndex: CursorSmoother.CursorEventIndex?, portraitQuality: PortraitSegmenter.Quality,
        context: CIContext, backdropCache: FrameBackdropCache?, portraitCache: PortraitRenderCache?,
        redactions: [RedactionRegion], callouts: [CalloutAnnotation], subtitleText: String?,
        chapters: [VideoChapter], disableZoom: Bool
    ) {
        cg.translateBy(x: 0, y: outputSize.height)
        cg.scaleBy(x: 1, y: -1)

        let activeSegment = TimelineSegmentBuilder.segment(atSourceUs: sourceUs, in: timeline.segments)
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

        let hasScreenTrack = project.tracks.contains { $0.type == .macScreen || $0.type == .iosScreen }
        let cameraTrack = project.tracks.first { $0.type == .camera }
        let isCameraOnly = !hasScreenTrack && cameraTrack != nil
        let isRealVideoCamera = cameraTrack.map { MediaTrackImageLoader.isVideoTrack($0) } ?? false
        let usableCameraImage: CGImage? = {
            guard let cameraTrack, let cameraImage else { return nil }
            let isInWarmupWindow = sourceUs < cameraTrack.startOffsetUs + 500_000
            if isRealVideoCamera && isInWarmupWindow && FrameCanvasLayout.isEffectivelyBlackFrame(cameraImage) {
                return nil
            }
            return cameraImage
        }()

        let primaryImage: CGImage?
        let contentRect: CGRect
        if isCameraOnly {
            primaryImage = nil
            contentRect = rawContentRect
        } else if layout == .iosShowcase {
            primaryImage = iosImage ?? screenImage
            let iosAspect = primaryImage.map { CGFloat($0.width) / CGFloat(max(1, $0.height)) } ?? (9.0 / 19.5)
            let h = rawContentRect.height
            let w = min(rawContentRect.width, h * iosAspect)
            contentRect = CGRect(x: (outputSize.width - w) * 0.5, y: rawContentRect.minY, width: w, height: h)
        } else {
            primaryImage = screenImage
            if let primaryImage, primaryImage.width > 0, primaryImage.height > 0 {
                contentRect = FrameCanvasLayout.aspectFitRect(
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

        let zoomedRect = FrameCanvasLayout.applyZoom(zoom, to: contentRect)
        let hasVisualTrack = hasScreenTrack || cameraTrack != nil
        if isCameraOnly {
            if let usableCameraImage,
               let portraitCG = PortraitSegmenter.renderFullFramePortrait(
                cameraImage: usableCameraImage,
                mode: project.style.portraitMode,
                mirrored: project.style.portraitMirrored,
                beautyEnabled: project.style.portraitBeautyEnabled,
                quality: portraitQuality,
                targetSize: zoomedRect.size,
                context: context,
                cache: portraitCache
               ) {
                FrameCanvasPrimitives.drawCGImageFlipped(portraitCG, in: zoomedRect, cg: cg)
            } else {
                cg.setFillColor(CGColor(red: 0.09, green: 0.11, blue: 0.16, alpha: 1))
                cg.fill(zoomedRect)
            }
        } else if let primaryImage {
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
        if !callouts.isEmpty {
            CalloutOverlay.draw(
                callouts,
                sourceUs: sourceUs,
                zoomedRect: zoomedRect,
                visibleBounds: contentRect,
                canvasSize: outputSize,
                in: cg
            )
        }

        let cursorState = cursorIndex.map {
            CursorSmoother.state(atUs: sourceUs, index: $0, idleFadeEnabled: project.style.cursorIdleFadeEnabled)
        } ?? CursorSmoother.state(
            atUs: sourceUs,
            events: events,
            precomputedSamples: smoothedCursorSamples,
            idleFadeEnabled: project.style.cursorIdleFadeEnabled
        )
        if hasScreenTrack, layout == .macWithPip, let cursorState, cursorState.hasPointer {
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
            if project.style.cursorEnabled, cursorState.opacity > 0.01 {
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

        if !isCameraOnly && layout == .macWithPip && project.style.portraitMode != "off",
           cameraTrack != nil {
            if usableCameraImage != nil || !isRealVideoCamera {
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
                let pRect = FrameCanvasLayout.portraitRect(
                    corner: project.style.portraitCorner,
                    size: CGSize(width: portraitWidth, height: portraitHeight),
                    margin: margin,
                    outputSize: outputSize
                )
                let shadowOffsetY = outputSize.height * 0.01
                let shadowBlur = outputSize.height * 0.028
                let shadowSprite = portraitCache?.shadowSprite(
                    shape: project.style.portraitShape,
                    size: pRect.size,
                    offsetY: shadowOffsetY,
                    blur: shadowBlur
                )
                cg.saveGState()
                if let shadowSprite {
                    let spriteRect = pRect.insetBy(dx: -shadowSprite.pad, dy: -shadowSprite.pad)
                    FrameCanvasPrimitives.drawCGImageFlipped(shadowSprite.image, in: spriteRect, cg: cg)
                } else {
                    cg.setShadow(
                        offset: CGSize(width: 0, height: -shadowOffsetY),
                        blur: shadowBlur,
                        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
                    )
                }
                if let usableCameraImage,
                   let portraitCG = PortraitSegmenter.renderPortrait(
                    cameraImage: usableCameraImage,
                    mode: project.style.portraitMode,
                    shape: project.style.portraitShape,
                    mirrored: project.style.portraitMirrored,
                    beautyEnabled: project.style.portraitBeautyEnabled,
                    quality: portraitQuality,
                    targetSize: pRect.size,
                    context: context,
                    cache: portraitCache
                   ) {
                    FrameCanvasPrimitives.drawCGImageFlipped(portraitCG, in: pRect, cg: cg)
                } else {
                    FrameCanvasPrimitives.drawPlaceholderPortrait(in: pRect, cg: cg)
                }
                cg.restoreGState()
            }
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
                backdropCache: backdropCache,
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
}
