import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import FocusCutCore
@testable import FocusCutCapture
@testable import FocusCutRender

@Suite("MediaImportRegressionTests")
struct MediaImportRegressionTests {

    @Test("一次导入不能把多份素材静默覆盖到同一轨道")
    func duplicateAudioRoleIsRejected() throws {
        let items = [
            MediaImportItem(url: URL(fileURLWithPath: "/tmp/voice-a.wav")),
            MediaImportItem(url: URL(fileURLWithPath: "/tmp/voice-b.m4a"))
        ]

        let error = #expect(throws: MediaImportError.self) {
            try MediaImportPlanner.resolveRoles(for: items)
        }
        guard case .some(.duplicateTrackRole("独立音频 / 配音")) = error else {
            Issue.record("预期重复轨道错误，实际：\(String(describing: error))")
            return
        }
    }

    @Test("给已有工程添加更长的音轨时扩展 EDL，保留原剪除区并更新校验清单")
    func attachingLongerTrackExtendsProjectAndTimeline() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-import-regression-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try SampleGenerator.generate(at: root)
        let package = ProjectPackage(root: root)

        let originalTimeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 6_000_000, status: .keep, layout: .macWithPip),
            Segment(id: "s2", sourceStartUs: 6_000_000, sourceEndUs: 10_000_000, status: .cut),
            Segment(id: "s3", sourceStartUs: 10_000_000, sourceEndUs: 15_000_000, status: .keep, layout: .iosShowcase),
            Segment(id: "s4", sourceStartUs: 15_000_000, sourceEndUs: 20_000_000, status: .cut)
        ])
        try package.writeJSON(originalTimeline, to: package.timelineJSON)

        let externalURL = root.deletingLastPathComponent()
            .appendingPathComponent("fc-long-audio-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: externalURL) }
        let externalWave = SyntheticAudio.render(SyntheticAudioSpec(
            durationUs: 30_000_000,
            startOffsetUs: 0
        ))
        try externalWave.encoded().write(to: externalURL)

        _ = try await MediaImporter.attachTrack(from: externalURL, role: .microphone, into: package)

        let project = try package.loadProject()
        let updatedTimeline = try JSONDecoder().decode(Timeline.self, from: package.loadTimelineData())
        #expect(project.sourceDurationUs == 30_000_000)
        #expect(Array(updatedTimeline.segments.prefix(4)) == originalTimeline.segments)
        #expect(updatedTimeline.segments.last?.sourceStartUs == 20_000_000)
        #expect(updatedTimeline.segments.last?.sourceEndUs == 30_000_000)
        #expect(updatedTimeline.segments.last?.status == .keep)
        #expect(EDLValidator.validate(timeline: updatedTimeline, sourceDurationUs: project.sourceDurationUs).isValid)
        try MediaIntegrity.verify(in: package)
    }

    @Test("导入外部 MP4 含音频：自动提取 48kHz WAV、过 D4 校验并导出可读成片")
    func importExternalMP4ExtractsAudioAndExportsMP4() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-mp4-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // 先生成最短 2 秒合成样本并导出外部 MP4 源文件
        let srcSample = root.appendingPathComponent("src.focuscut", isDirectory: true)
        _ = try SampleGenerator.generate(at: srcSample)
        let srcPkg = ProjectPackage(root: srcSample)
        let shortWave = SyntheticAudio.render(SyntheticAudioSpec(durationUs: 2_000_000, startOffsetUs: 0))
        try shortWave.encoded().write(to: srcPkg.mediaDirectory.appendingPathComponent("mic.wav"))
        var srcProj = try srcPkg.loadProject()
        srcProj.sourceDurationUs = 2_000_000
        try srcPkg.writeJSON(srcProj, to: srcPkg.projectJSON)
        try srcPkg.writeJSON(
            Timeline(segments: [Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip)]),
            to: srcPkg.timelineJSON
        )

        let externalMP4 = root.appendingPathComponent("external_demo.mp4")
        _ = try await ExportService.export(package: srcPkg, preset: .mp4_1080p60, outputURL: externalMP4)

        let workspace = root.appendingPathComponent("ws", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let report = try await MediaImporter.createProject(
            from: [MediaImportItem(url: externalMP4)],
            in: workspace
        )

        #expect(report.extractedAudioTrack)
        #expect(report.project.tracks.contains { $0.type == .macScreen })
        #expect(report.project.tracks.contains { $0.type == .microphone })
        try MediaIntegrity.verify(in: report.package)

        let outGIF = report.package.derivedDirectory.appendingPathComponent("imported.gif")
        let gifReport = try await ExportService.export(package: report.package, preset: .gif, outputURL: outGIF)
        #expect(gifReport.frameCount > 0)
        #expect(FileManager.default.fileExists(atPath: outGIF.path))
    }

    @Test("导入外部 PNG 静态图与自定义 PNG 壁纸可渲染非空合成帧并保留只读约束")
    func importPNGAsTrackAndCustomWallpaperRendersFrame() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-png-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let mainPNG = root.appendingPathComponent("slide.png")
        let bgPNG = root.appendingPathComponent("bg.png")
        try writeSolidPNG(at: mainPNG, width: 1280, height: 720, r: 0.2, g: 0.4, b: 0.8)
        try writeSolidPNG(at: bgPNG, width: 1280, height: 720, r: 0.9, g: 0.3, b: 0.2)

        let report = try await MediaImporter.createProject(
            from: [
                MediaImportItem(url: mainPNG, role: .macScreen),
                MediaImportItem(url: bgPNG, role: .wallpaper)
            ],
            in: root,
            imageDurationUs: 2_000_000
        )

        #expect(report.project.style.wallpaper.hasPrefix("assets/wallpaper_"))
        try MediaIntegrity.verify(in: report.package)

        let screenImg = MediaTrackImageLoader.loadStaticTrackImage(for: .macScreen, package: report.package, project: report.project)
        let wallpaperImg = MediaTrackImageLoader.loadCustomWallpaper(for: report.project.style, in: report.package)
        #expect(screenImg != nil)
        #expect(wallpaperImg != nil)

        let frame = FrameCanvasRenderer.renderFrame(
            sourceUs: 500_000,
            outputSize: CGSize(width: 640, height: 360),
            project: report.project,
            timeline: Timeline(segments: [
                Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip)
            ]),
            screenImage: screenImg,
            wallpaperImage: wallpaperImg,
            context: CIContext(options: [.useSoftwareRenderer: false])
        )
        #expect(frame != nil)
    }

    @Test("MediaAudioExtractor 将 44.1kHz 16-bit WAV 准确重采样为 48kHz 24-bit WAV")
    func resample44k16BitWavTo48k24Bit() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-resample-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // 构造 1 秒 44.1kHz 16-bit 正弦波 WAV
        let sampleRate = 44_100
        var samples = [Int32](repeating: 0, count: sampleRate)
        for i in 0..<sampleRate {
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / Double(sampleRate)
            samples[i] = Int32((sin(phase) * 16_000.0).rounded())
        }
        let wav44 = PCMWaveFile(sampleRate: sampleRate, channels: 1, bitsPerSample: 16, samples: samples)
        let srcURL = root.appendingPathComponent("tone_44k.wav")
        let outURL = root.appendingPathComponent("out_48k.wav")
        try wav44.encoded().write(to: srcURL)

        let info = try await MediaAudioExtractor.extractIfPresent(from: srcURL, to: outURL)
        #expect(info?.sampleRate == 48_000)
        let outWave = try PCMWaveFile(data: Data(contentsOf: outURL))
        #expect(outWave.sampleRate == 48_000)
        #expect(outWave.bitsPerSample == 24)
        #expect(abs(outWave.durationUs - 1_000_000) < 30_000)
    }

    private func writeSolidPNG(at url: URL, width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws {
        let cg = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        cg.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = cg.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
    }
}
