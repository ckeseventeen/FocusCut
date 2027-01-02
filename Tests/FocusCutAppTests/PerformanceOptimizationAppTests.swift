import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
import Testing

@Suite("PerformanceOptimizationAppTests")
struct PerformanceOptimizationAppTests {

    private func makeWorkspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-perf-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSolidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> CGImage {
        let cg = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        cg.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(cg.makeImage())
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    private func writeSyntheticVideo(at url: URL, width: Int, height: Int, frameCount: Int, fps: Int32) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let pool = try #require(adaptor.pixelBufferPool)
        for idx in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            var pb: CVPixelBuffer?
            #expect(CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb) == kCVReturnSuccess)
            let buffer = try #require(pb)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                let shade = UInt8(min(255, idx * 12))
                for y in 0..<height {
                    for x in 0..<width {
                        let offset = y * bytesPerRow + x * 4
                        ptr[offset] = shade
                        ptr[offset + 1] = 100
                        ptr[offset + 2] = UInt8(255 - Int(shade))
                        ptr[offset + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let pts = CMTime(value: CMTimeValue(idx), timescale: fps)
            #expect(adaptor.append(buffer, withPresentationTime: pts))
        }
        input.markAsFinished()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writer.finishWriting { cont.resume() }
        }
        #expect(writer.status == .completed)
    }

    private func regionBytes(in image: CGImage, bottomFraction: CGFloat) -> [UInt8] {
        let w = image.width
        let h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let cg = CGContext(
            data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }
        cg.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let startRow = max(0, Int(CGFloat(h) * (1.0 - bottomFraction)))
        return Array(buf[(startRow * w * 4)...])
    }

    @Test("PortraitRenderCache: 同源 CGImage 命中缓存、换帧或改参数失效，阴影精灵复用")
    func portraitRenderCacheAndShadowReuse() throws {
        let ci = CIContext(options: [.useSoftwareRenderer: false])
        let cache = PortraitRenderCache()
        let camA = try makeSolidImage(width: 160, height: 120, r: 0.9, g: 0.2, b: 0.2)
        let camB = try makeSolidImage(width: 160, height: 120, r: 0.2, g: 0.2, b: 0.9)

        let p1 = try #require(PortraitSegmenter.renderPortrait(
            cameraImage: camA, mode: "solid", shape: "circle", quality: .preview,
            targetSize: CGSize(width: 80, height: 80), context: ci, cache: cache
        ))
        let p2 = try #require(PortraitSegmenter.renderPortrait(
            cameraImage: camA, mode: "solid", shape: "circle", quality: .preview,
            targetSize: CGSize(width: 80, height: 80), context: ci, cache: cache
        ))
        #expect(p1 === p2)
        #expect(cache.cacheHits == 1)
        #expect(cache.cacheMisses == 1)

        // 更换图片实例或参数必须重新生成
        let p3 = try #require(PortraitSegmenter.renderPortrait(
            cameraImage: camB, mode: "solid", shape: "circle", quality: .preview,
            targetSize: CGSize(width: 80, height: 80), context: ci, cache: cache
        ))
        #expect(p3 !== p2)
        #expect(cache.cacheMisses == 2)

        _ = try #require(PortraitSegmenter.renderPortrait(
            cameraImage: camB, mode: "solid", shape: "rounded_rect", quality: .preview,
            targetSize: CGSize(width: 80, height: 80), context: ci, cache: cache
        ))
        #expect(cache.cacheMisses == 3)

        let s1 = try #require(cache.shadowSprite(shape: "circle", size: CGSize(width: 80, height: 80), offsetY: 5, blur: 12))
        let s2 = try #require(cache.shadowSprite(shape: "circle", size: CGSize(width: 80, height: 80), offsetY: 5, blur: 12))
        #expect(s1.image === s2.image)
        #expect(cache.shadowCacheHits == 1)
    }

    @Test("FrameBackdropCache: 字幕胶囊缓存命中与重置，且底部字幕区域真实绘制")
    func subtitleBannerCacheHitAndPixels() throws {
        let ci = CIContext(options: [.useSoftwareRenderer: false])
        let backdropCache = FrameBackdropCache()
        var project = SampleSpec.project
        project.sourceDurationUs = 4_000_000
        project.style.portraitMode = "off"
        project.style.subtitlesBurnEnabled = true
        project.tracks = [Track(id: "t_mac", type: .macScreen, file: "media/screen.png", startOffsetUs: 0)]
        let screenImage = try makeSolidImage(width: 320, height: 180, r: 0.15, g: 0.2, b: 0.25)
        let timeline = Timeline(segments: [
            Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 4_000_000, status: .keep, layout: .macWithPip)
        ])

        let noSub = try #require(FrameCanvasRenderer.renderFrame(
            sourceUs: 500_000, outputSize: CGSize(width: 320, height: 180),
            project: project, timeline: timeline, screenImage: screenImage, context: ci,
            backdropCache: backdropCache, subtitleText: nil
        ))
        let sub1 = try #require(FrameCanvasRenderer.renderFrame(
            sourceUs: 500_000, outputSize: CGSize(width: 320, height: 180),
            project: project, timeline: timeline, screenImage: screenImage, context: ci,
            backdropCache: backdropCache, subtitleText: "缓存字幕测试"
        ))
        let sub2 = try #require(FrameCanvasRenderer.renderFrame(
            sourceUs: 600_000, outputSize: CGSize(width: 320, height: 180),
            project: project, timeline: timeline, screenImage: screenImage, context: ci,
            backdropCache: backdropCache, subtitleText: "缓存字幕测试"
        ))

        #expect(backdropCache.subtitleCacheHits == 1)
        #expect(regionBytes(in: noSub, bottomFraction: 0.25) != regionBytes(in: sub1, bottomFraction: 0.25))
        #expect(regionBytes(in: sub1, bottomFraction: 0.25) == regionBytes(in: sub2, bottomFraction: 0.25))

        backdropCache.reset()
        #expect(backdropCache.subtitleCacheHits == 0)
    }

    @Test("PreviewRenderWorker: 同时间戳改样式命中解帧与人像缓存，且新样式像素实时生效")
    func previewWorkerCachesDecodedFrameAndPortrait() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }
        let pkg = ProjectPackage(root: ws.appendingPathComponent("cache-test.focuscut", isDirectory: true))
        for dir in [pkg.mediaDirectory, pkg.dataDirectory, pkg.historyDirectory, pkg.derivedDirectory] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try await writeSyntheticVideo(at: pkg.mediaDirectory.appendingPathComponent("screen.mov"), width: 320, height: 180, frameCount: 10, fps: 10)
        let cam = try makeSolidImage(width: 120, height: 120, r: 0.2, g: 0.8, b: 0.4)
        try writePNG(cam, to: pkg.mediaDirectory.appendingPathComponent("cam.png"))

        var project = SampleSpec.project
        project.sourceDurationUs = 1_000_000
        project.style.wallpaper = "solid_slate"
        project.style.paddingPx = 40
        project.style.portraitMode = "solid"
        project.style.subtitlesBurnEnabled = false
        project.tracks = [
            Track(id: "t_mac", type: .macScreen, file: "media/screen.mov", startOffsetUs: 0),
            Track(id: "t_cam", type: .camera, file: "media/cam.png", startOffsetUs: 0)
        ]
        let timeline = Timeline(segments: [
            Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 1_000_000, status: .keep, layout: .macWithPip)
        ])

        let worker = PreviewRenderWorker()
        let img1 = try #require(await worker.render(PreviewRenderRequest(
            package: pkg, project: project, timeline: timeline, sourceUs: 200_000,
            events: [], smoothedCursorSamples: [], outputSize: CGSize(width: 320, height: 180)
        )))
        project.style.wallpaper = "gradient_warm"
        let img2 = try #require(await worker.render(PreviewRenderRequest(
            package: pkg, project: project, timeline: timeline, sourceUs: 200_000,
            events: [], smoothedCursorSamples: [], outputSize: CGSize(width: 320, height: 180)
        )))

        let stats = await worker.cacheStats()
        #expect(stats.frameHits >= 1)
        #expect(stats.portraitHits >= 1)
        #expect(regionBytes(in: img1, bottomFraction: 0.08) != regionBytes(in: img2, bottomFraction: 0.08))
    }

    @Test("EditorModel: 派生索引在初始化、跳转、改字、剪除与撤销重做时保持一致")
    @MainActor
    func editorModelDerivedIndicesStaySynced() {
        var project = SampleSpec.project
        project.sourceDurationUs = 5_000_000
        let timeline = Timeline(
            segments: [
                Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip),
                Segment(id: "seg_0002", sourceStartUs: 2_000_000, sourceEndUs: 5_000_000, status: .keep, layout: .macWithPip),
            ],
            zooms: [
                Zoom(id: "z2", sourceStartUs: 3_000_000, sourceEndUs: 4_000_000, targetPoint: TargetPoint(x: 0.5, y: 0.5), scale: 1.6),
                Zoom(id: "z1", sourceStartUs: 700_000, sourceEndUs: 1_500_000, targetPoint: TargetPoint(x: 0.5, y: 0.5), scale: 1.4),
            ]
        )
        let transcript = Transcript(
            language: "zh",
            model: "test",
            words: [
                Word(text: "你好", startUs: 100_000, endUs: 600_000, confidence: 0.9),
                Word(text: "跨段", startUs: 1_800_000, endUs: 2_600_000, confidence: 0.9), // midpoint 2_200_000 -> seg_0002
                Word(text: "尾漂移", startUs: 5_200_000, endUs: 5_600_000, confidence: 0.9), // clamped -> seg_0002
            ]
        )
        let model = EditorModel(project: project, timeline: timeline, transcript: transcript)
        #expect(model.sortedZooms.map(\.id) == ["z1", "z2"])
        #expect(model.transcriptSegmentBuckets.count == 2)
        #expect(model.transcriptSegmentBuckets[0].wordIndices == [0])
        #expect(model.transcriptSegmentBuckets[1].wordIndices == [1, 2])
        #expect(model.orphanedWordIndices.isEmpty)
        #expect(model.segmentIndex(containingWordAt: 0) == 0)
        #expect(model.segmentIndex(containingWordAt: 1) == 1)
        #expect(model.segmentIndex(containingWordAt: 2) == 1)

        model.playheadUs = 300_000
        #expect(model.activeSegmentID == "seg_0001")
        #expect(model.activeWordIndex == 0)
        model.playheadUs = 2_100_000
        #expect(model.activeSegmentID == "seg_0002")
        #expect(model.activeWordIndex == 1)

        model.select(wordAt: 0, extend: false)
        model.cutSelection()
        #expect(model.isWordCut(0))
        model.undo()
        #expect(!model.isWordCut(0))
        model.renameWord(at: 0, to: "改后")
        #expect(model.words[0].text == "改后")
        model.undo()
        #expect(model.words[0].text == "你好")
        model.redo()
        #expect(model.words[0].text == "改后")
    }

    @Test("SequentialVideoFrameCursor: 跨帧跳转时跳过中间帧 CGImage 物化")
    func sequentialCursorSkipsIntermediateMaterialization() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }
        let movURL = ws.appendingPathComponent("seq.mov")
        try await writeSyntheticVideo(at: movURL, width: 160, height: 90, frameCount: 20, fps: 10)

        let ci = CIContext(options: [.useSoftwareRenderer: false])
        let cursor = try await SequentialVideoFrameCursor.create(url: movURL, startOffsetUs: 0)
        _ = try #require(try cursor.image(atSourceUs: 0, context: ci))
        _ = try #require(try cursor.image(atSourceUs: 1_500_000, context: ci))

        #expect(cursor.materializedFrameCount == 2)
        #expect(cursor.skippedSampleCount > 0)
    }
}
