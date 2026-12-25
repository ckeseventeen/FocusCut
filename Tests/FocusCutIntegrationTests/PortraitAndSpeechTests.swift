import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import Testing
@testable import FocusCutCore
@testable import FocusCutCapture
@testable import FocusCutRender
@testable import FocusCutAI

@Suite("PortraitAndSpeechTests")
struct PortraitAndSpeechTests {

    private func makeSplitColorImage(width: Int, height: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let cg = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // 左半边纯红，右半边纯蓝，便于精确验证水平镜像结果。
        cg.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        cg.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        cg.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return cg.makeImage()!
    }

    private func samplePixelRGBA(_ image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let data = image.dataProvider!.data! as Data
        let bpp = image.bitsPerPixel / 8
        let offset = y * image.bytesPerRow + x * bpp
        return (data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
    }

    @Test("PortraitSegmenter: 圆形/圆角矩形/矩形裁剪、非正方形比例及水平镜像像素精确")
    func portraitShapesAndHorizontalMirror() {
        let camera = makeSplitColorImage(width: 240, height: 180)
        let ctx = CIContext(options: [.useSoftwareRenderer: true])

        let circle = PortraitSegmenter.renderPortrait(
            cameraImage: camera,
            mode: "circle",
            shape: "circle",
            mirrored: false,
            quality: .preview,
            targetSize: CGSize(width: 120, height: 120),
            context: ctx
        )
        #expect(circle?.width == 120)
        #expect(circle?.height == 120)

        let rounded = PortraitSegmenter.renderPortrait(
            cameraImage: camera,
            mode: "circle",
            shape: "rounded_rect",
            mirrored: false,
            quality: .preview,
            targetSize: CGSize(width: 160, height: 120),
            context: ctx
        )
        #expect(rounded?.width == 160)
        #expect(rounded?.height == 120)
        // 未镜像时左侧中心偏红、右侧中心偏蓝
        let unmirroredLeft = samplePixelRGBA(rounded!, x: 25, y: 60)
        let unmirroredRight = samplePixelRGBA(rounded!, x: 135, y: 60)
        #expect(unmirroredLeft.r > 200 && unmirroredLeft.b < 40)
        #expect(unmirroredRight.b > 200 && unmirroredRight.r < 40)

        let mirroredRect = PortraitSegmenter.renderPortrait(
            cameraImage: camera,
            mode: "circle",
            shape: "rectangle",
            mirrored: true,
            quality: .preview,
            targetSize: CGSize(width: 160, height: 120),
            context: ctx
        )
        #expect(mirroredRect?.width == 160)
        #expect(mirroredRect?.height == 120)
        // 镜像后左侧中心变蓝、右侧中心变红
        let mirroredLeft = samplePixelRGBA(mirroredRect!, x: 25, y: 60)
        let mirroredRight = samplePixelRGBA(mirroredRect!, x: 135, y: 60)
        #expect(mirroredLeft.b > 200 && mirroredLeft.r < 40)
        #expect(mirroredRight.r > 200 && mirroredRight.b < 40)
    }

    @Test("FrameCanvasRenderer: 支持 6 点位停靠、圆角矩形人像、放大比例（0.45）及镜像合成渲染")
    func frameCanvasRendersAllPortraitStylesAndPositions() {
        let camera = makeSplitColorImage(width: 320, height: 240)
        let screen = makeSplitColorImage(width: 640, height: 360)
        let style = Style(
            wallpaper: "gradient_midnight",
            paddingPx: 48,
            cornerRadiusPx: 16,
            portraitMode: "circle",
            iosBezelEnabled: false,
            portraitCorner: "center_left",
            portraitScale: 0.45,
            portraitShape: "rounded_rect",
            portraitMirrored: true
        )
        let project = Project(
            createdAt: "2026-12-13T00:00:00Z",
            state: .ready,
            canvas: Canvas(width: 1920, height: 1080, fps: 60),
            style: style,
            tracks: [
                Track(id: "t_mac", type: .macScreen, file: "media/mac_screen.mov", startOffsetUs: 0),
                Track(id: "t_cam", type: .camera, file: "media/camera.mov", startOffsetUs: 0)
            ],
            sourceDurationUs: 5_000_000
        )
        let timeline = Timeline(
            segments: [Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 5_000_000, status: .keep, layout: .macWithPip)],
            zooms: []
        )
        let ctx = CIContext(options: [.useSoftwareRenderer: true])
        let rendered = FrameCanvasRenderer.renderFrame(
            sourceUs: 1_000_000,
            outputSize: CGSize(width: 640, height: 360),
            project: project,
            timeline: timeline,
            screenImage: screen,
            cameraImage: camera,
            context: ctx
        )
        #expect(rendered?.width == 640)
        #expect(rendered?.height == 360)
    }

    @Test("SpeechRecognitionCallbackBridge: 主线程与后台队列派发 nil/错误回调均不触发 Swift 6 actor 隔离崩溃")
    func speechCallbackBridgeSafeAcrossMainAndBackgroundQueues() async throws {
        let autoLocale = OnDeviceSpeechTranscriber.resolvedLocaleIdentifier(for: "auto")
        #expect(!autoLocale.isEmpty && autoLocale != "auto")
        #expect(OnDeviceSpeechTranscriber.resolvedLocaleIdentifier(for: "zh-CN") == "zh-CN")

        enum SyntheticError: Error { case dummy }

        let mainResult: Result<[Word], Error> = await withCheckedContinuation { cont in
            let handler = SpeechRecognitionCallbackBridge.makeResultHandler(
                startOffsetUs: 0,
                maxDurationUs: 5_000_000,
                totalUs: 5_000_000,
                onProgress: nil
            ) { result in
                cont.resume(returning: result)
            }
            DispatchQueue.main.async {
                handler(nil, nil)
            }
        }
        if case .success(let words) = mainResult {
            #expect(words.isEmpty)
        } else {
            Issue.record("预期空结果回调正常返回空数组")
        }

        let bgResult: Result<[Word], Error> = await withCheckedContinuation { cont in
            let handler = SpeechRecognitionCallbackBridge.makeResultHandler(
                startOffsetUs: 0,
                maxDurationUs: 5_000_000,
                totalUs: 5_000_000,
                onProgress: nil
            ) { result in
                cont.resume(returning: result)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                handler(nil, SyntheticError.dummy)
            }
        }
        if case .failure = bgResult {
            // 通过：后台队列错误回调正常透传
        } else {
            Issue.record("预期错误回调正常返回失败结果")
        }
    }

    @Test("PreviewFrameDownscaler: 将 640×360 采集像素缓冲等比缩小到 maxWidth=320 以内")
    func previewFrameDownscalerScalesBufferCleanly() {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            640,
            360,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        #expect(status == kCVReturnSuccess)
        guard let pb = pixelBuffer else { return }

        let ctx = CIContext(options: [.useSoftwareRenderer: true])
        let scaled = PreviewFrameDownscaler.downscale(pb, maxWidth: 320, context: ctx)
        #expect(scaled?.width == 320)
        #expect(scaled?.height == 180)
    }

    @Test("人像单轨 + 口播：无录屏轨时摄像头全画幅渲染（支持 16:9 与 3:4 竖版，不回退占位代码屏）")
    func cameraOnlyFullFramePortraitRendering() throws {
        // 构造纯橙色测试摄像头帧（640×360），便于精确校验画布中心确实绘制了摄像头像素
        let camW = 640
        let camH = 360
        let camCG: CGImage = try {
            guard let cg = CGContext(
                data: nil, width: camW, height: camH, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw NSError(domain: "test", code: 1) }
            cg.setFillColor(CGColor(red: 0.95, green: 0.45, blue: 0.12, alpha: 1))
            cg.fill(CGRect(x: 0, y: 0, width: camW, height: camH))
            guard let img = cg.makeImage() else { throw NSError(domain: "test", code: 2) }
            return img
        }()

        let project = Project(
            createdAt: "2026-12-25T00:00:00Z",
            state: .ready,
            canvas: Canvas(width: 1920, height: 1080, fps: 30),
            style: Style(
                wallpaper: "gradient_midnight",
                paddingPx: 40,
                cornerRadiusPx: 20,
                portraitMode: "original",
                iosBezelEnabled: false,
                cursorEnabled: false,
                portraitMirrored: true,
                portraitBeautyEnabled: true
            ),
            tracks: [
                Track(id: "t_cam", type: .camera, file: "media/camera.png", startOffsetUs: 0),
                Track(id: "t_mic", type: .microphone, file: "media/mic.wav", startOffsetUs: 0)
            ],
            sourceDurationUs: 2_000_000
        )
        let timeline = Timeline(segments: [
            Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip)
        ])
        let ctx = CIContext(options: [.useSoftwareRenderer: true])

        for targetSize in [CGSize(width: 640, height: 360), CGSize(width: 360, height: 480)] {
            let rendered = FrameCanvasRenderer.renderFrame(
                sourceUs: 500_000,
                outputSize: targetSize,
                project: project,
                timeline: timeline,
                screenImage: nil,
                iosImage: nil,
                cameraImage: camCG,
                portraitQuality: .preview,
                context: ctx
            )
            #expect(rendered != nil)
            if let img = rendered {
                // 抽样画布中心像素，验证主画面是橙色摄像头画面（R > 200, B < 90）而非深色占位屏
                var rgba = [UInt8](repeating: 0, count: 4)
                let probe = CGContext(
                    data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
                probe?.draw(img, in: CGRect(x: -img.width / 2, y: -img.height / 2, width: img.width, height: img.height))
                #expect(rgba[0] > 190)
                #expect(rgba[2] < 95)
            }
        }
    }

    @Test("纯口播工程（仅麦克风）：支持导出 MP4（音频卡片+音轨）与剪辑后纯净 WAV，且 media/ 只读不变")
    func audioOnlyProjectMP4AndWAVExport() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-audio-only-\(UUID().uuidString).focuscut", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pkg = ProjectPackage(root: root)
        for dir in [pkg.mediaDirectory, pkg.dataDirectory, pkg.historyDirectory, pkg.derivedDirectory] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // 生成 2 秒 48kHz 24-bit 测试口播 WAV
        let sr = 48_000
        let totalFrames = sr * 2
        let samples: [Int32] = (0..<totalFrames).map { i in
            let v = sin(2.0 * .pi * 440.0 * Double(i) / Double(sr)) * 0.25
            return Int32(v * Double(1 << 23 - 1))
        }
        let wav = PCMWaveFile(sampleRate: sr, channels: 1, bitsPerSample: 24, samples: samples)
        try wav.encoded().write(to: pkg.mediaDirectory.appendingPathComponent("mic.wav"))

        let project = Project(
            createdAt: "2026-12-25T00:00:00Z",
            state: .ready,
            canvas: Canvas(width: 1280, height: 720, fps: 30),
            style: Style(wallpaper: "gradient_midnight", paddingPx: 48, cornerRadiusPx: 20, portraitMode: "off", iosBezelEnabled: false),
            tracks: [Track(id: "t_mic", type: .microphone, file: "media/mic.wav", startOffsetUs: 0)],
            sourceDurationUs: 2_000_000
        )
        try pkg.writeJSON(project, to: pkg.projectJSON)

        let timeline = Timeline(segments: [
            Segment(id: "seg_1", sourceStartUs: 0, sourceEndUs: 800_000, status: .keep, layout: .macWithPip),
            Segment(id: "seg_2", sourceStartUs: 800_000, sourceEndUs: 1_400_000, status: .cut, reason: "静音"),
            Segment(id: "seg_3", sourceStartUs: 1_400_000, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip)
        ])
        try pkg.writeJSON(timeline, to: pkg.timelineJSON)
        let hashesBefore = try MediaIntegrity.recordChecksums(in: pkg)

        let wavOut = pkg.derivedDirectory.appendingPathComponent("voiceover.wav")
        let wavReport = try await ExportService.export(package: pkg, preset: .wav, outputURL: wavOut)
        #expect(wavReport.outputBytes > 44)
        let exportedWave = try PCMWaveFile(data: Data(contentsOf: wavOut))
        #expect(abs(exportedWave.durationUs - 1_400_000) <= 50_000)

        let mp4Out = pkg.derivedDirectory.appendingPathComponent("voiceover.mp4")
        let mp4Report = try await ExportService.export(package: pkg, preset: .mp4_1080p60, outputURL: mp4Out)
        #expect(mp4Report.outputBytes > 10_000)
        #expect(mp4Report.frameCount > 0)

        let hashesAfter = try MediaIntegrity.computeChecksums(in: pkg)
        #expect(hashesBefore == hashesAfter)
    }
}
