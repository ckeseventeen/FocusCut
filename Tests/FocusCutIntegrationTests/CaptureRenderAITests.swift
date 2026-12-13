import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import Testing
@testable import FocusCutCore
@testable import FocusCutCapture
@testable import FocusCutRender
@testable import FocusCutAI

/// 覆盖采集时序、崩溃恢复、渲染导出与 AI 管线的真实端到端集成测试。
@Suite("CaptureRenderAITests")
struct CaptureRenderAITests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Capture & CrashRecovery

    @Test("TrackTimingController: 首帧前暂停不产生重复 0 PTS，暂停恢复后媒体时间与 startOffsetUs 精准")
    func trackTimingPreFirstSamplePauseAndResume() {
        let controller = TrackTimingController(sessionStartHostUs: 1_000_000)

        // 首帧到达前暂停 5 秒再恢复
        controller.pause(atHostUs: 1_200_000)
        controller.resume(atHostUs: 6_200_000)

        // 首帧在 6.5s 到达，有效偏移应为 (6.5 - 1.0) - 5.0 = 0.5s
        let first = controller.acceptSample(hostUs: 6_500_000)
        #expect(first.shouldWrite)
        #expect(first.mediaTimeUs == 0)
        #expect(controller.startOffsetUs == 500_000)

        // 第二帧在 6.55s 到达，应为 50ms 而非被压成 0
        let second = controller.acceptSample(hostUs: 6_550_000)
        #expect(second.shouldWrite)
        #expect(second.mediaTimeUs == 50_000)

        // 录制中暂停 2 秒，暂停期间丢样本，恢复后连续衔接
        controller.pause(atHostUs: 6_600_000)
        #expect(!controller.acceptSample(hostUs: 7_000_000).shouldWrite)
        controller.resume(atHostUs: 8_600_000)

        let afterResume = controller.acceptSample(hostUs: 8_700_000)
        #expect(afterResume.shouldWrite)
        #expect(afterResume.mediaTimeUs == 200_000)
    }

    @Test("CrashRecovery: 修复未封口 WAV、清洗半个多字节 UTF-8 事件行并剔除 0 字节损坏 .mov")
    func crashRecoveryHandlesCorruptMovAndTruncatedUTF8() async throws {
        let root = try makeTempDir("fc-crash-test")
        defer { try? FileManager.default.removeItem(at: root) }
        let pkg = ProjectPackage(root: root)
        for dir in [pkg.mediaDirectory, pkg.dataDirectory, pkg.historyDirectory, pkg.derivedDirectory] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // 1) 写入未封口（模拟 kill -9，header dataSize = 0）的真实 PCM WAV
        let micURL = pkg.mediaDirectory.appendingPathComponent("mic.wav")
        let wave = SyntheticAudio.render(SyntheticAudioSpec(durationUs: 2_000_000, startOffsetUs: 0))
        let wavWriter = try StreamingWaveWriter(outputURL: micURL, sampleRate: wave.sampleRate, channels: wave.channels, bitsPerSample: wave.bitsPerSample)
        // 写入 24-bit PCM 数据但不调用 close()，模拟强杀
        var pcm = Data(capacity: wave.samples.count * 3)
        for s in wave.samples {
            let v = UInt32(bitPattern: s)
            pcm.append(UInt8(v & 0xFF))
            pcm.append(UInt8((v >> 8) & 0xFF))
            pcm.append(UInt8((v >> 16) & 0xFF))
        }
        try wavWriter.append(pcmData: pcm)

        // 2) 放一个 0 字节残缺 camera.mov（模拟首分片未刷盘）
        let corruptCamURL = pkg.mediaDirectory.appendingPathComponent("camera.mov")
        FileManager.default.createFile(atPath: corruptCamURL.path, contents: Data())

        // 3) 写入 mouse_events.jsonl，末尾截断在 3 字节 UTF-8 符号 '⌘' (0xE2 0x8C 0x98) 中间
        var mouseBytes = Data("{\"tUs\":500000,\"type\":\"left_down\",\"x\":0.4,\"y\":0.5}\n".utf8)
        mouseBytes.append(contentsOf: "{\"tUs\":900000,\"type\":\"key_down\",\"x\":0.4,\"y\":0.5,\"keyCombo\":\"".utf8)
        mouseBytes.append(contentsOf: [0xE2, 0x8C]) // 截断的半个 '⌘'
        try mouseBytes.write(to: pkg.mouseEventsJSONL)

        // 4) 写入 state = recording 的 project.json
        let initialProject = Project(
            createdAt: "2026-12-12T00:00:00Z",
            state: .recording,
            canvas: Canvas(width: 1920, height: 1080, fps: 60),
            style: SampleSpec.project.style,
            tracks: [
                Track(id: "t_cam", type: .camera, file: "media/camera.mov", startOffsetUs: 0),
                Track(id: "t_mic", type: .microphone, file: "media/mic.wav", startOffsetUs: 0)
            ],
            sourceDurationUs: 0
        )
        try pkg.writeJSON(initialProject, to: pkg.projectJSON)

        let report = try #require(await CrashRecovery.recoverIfNeeded(package: pkg))
        #expect(report.previousState == .recording)
        #expect(report.validMouseEventCount == 1)
        #expect(report.droppedCorruptedLines == 1)
        #expect(report.availableTrackIDs == ["t_mic"])
        #expect(report.recoveredDurationUs >= 1_900_000)

        let recoveredProject = try pkg.loadProject()
        #expect(recoveredProject.state == .ready)
        #expect(recoveredProject.tracks.map(\.id) == ["t_mic"])
        try MediaIntegrity.verify(in: pkg)
    }

    @Test("RecordingSession: 空轨道与未录制状态机拦截准确且出错后不锁死会话")
    func recordingSessionStateGuards() async throws {
        let session = RecordingSession()
        await #expect(throws: RecordingSession.SessionError.self) {
            _ = try await session.stop()
        }

        let root = try makeTempDir("fc-session-guard")
        defer { try? FileManager.default.removeItem(at: root) }
        let emptyReq = RecordingRequest(
            packageRoot: root,
            configuration: CaptureConfiguration(),
            includeMacScreen: false,
            includeIOSScreen: false,
            includeCamera: false,
            includeMicrophone: false
        )
        await #expect(throws: RecordingSession.SessionError.self) {
            _ = try await session.start(emptyReq) {}
        }
        // 确认状态已复原为 idle（再次调用仍是 noTracksSelected 而非 alreadyActive）
        do {
            _ = try await session.start(emptyReq) {}
            Issue.record("预期抛出 noTracksSelected")
        } catch RecordingSession.SessionError.noTracksSelected {
            // 通过
        }
    }

    // MARK: - Render & Export

    @Test("VideoExporter: 音频明显短于视频时不发生 interleaver 死锁且正常封装音视频轨")
    func videoExportShortAudioDoesNotDeadlock() async throws {
        let root = try makeTempDir("fc-short-audio")
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try SampleGenerator.generate(at: root)
        let pkg = ProjectPackage(root: root)

        // 把 mic.wav 替换为仅 0.4 秒音频，但时间线长达 4 秒（10 倍长度差考验 interleaver）
        let shortWave = SyntheticAudio.render(SyntheticAudioSpec(durationUs: 400_000, startOffsetUs: 0))
        try shortWave.encoded().write(to: pkg.mediaDirectory.appendingPathComponent("mic.wav"))
        var project = try pkg.loadProject()
        project.sourceDurationUs = 4_000_000
        try pkg.writeJSON(project, to: pkg.projectJSON)
        let shortTimeline = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 4_000_000, status: .keep, layout: .macWithPip)
        ])
        try pkg.writeJSON(shortTimeline, to: pkg.timelineJSON)

        let mp4Out = root.appendingPathComponent("short_audio.mp4")
        let frames = try await VideoExporter.exportMP4(
            package: pkg,
            project: project,
            timeline: shortTimeline,
            events: [],
            config: VideoExportConfig(width: 640, height: 360, fps: 15, useHEVC: false, portraitQuality: .preview),
            outputURL: mp4Out
        )
        #expect(frames == 60)

        let asset = AVURLAsset(url: mp4Out)
        let vTracks = try await asset.loadTracks(withMediaType: .video)
        let aTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(vTracks.count == 1)
        #expect(aTracks.count == 1)
    }

    @Test("FocusCutVideoCompositor.sourceTimeUs 准确跳过 cut 段将时间线时间映射回源时间（D3）")
    func compositorMapsCompositionTimeToSourceTime() {
        let timeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .keep, layout: .macWithPip),
            Segment(id: "s2", sourceStartUs: 2_000_000, sourceEndUs: 5_000_000, status: .cut),
            Segment(id: "s3", sourceStartUs: 5_000_000, sourceEndUs: 9_000_000, status: .keep, layout: .iosShowcase)
        ])
        #expect(FocusCutVideoCompositor.sourceTimeUs(forCompositionUs: 1_500_000, timeline: timeline) == 1_500_000)
        // 时间线 2.5s 跨过 3s 剪除段，应落在源时间 5.5s
        #expect(FocusCutVideoCompositor.sourceTimeUs(forCompositionUs: 2_500_000, timeline: timeline) == 5_500_000)
    }

    @Test("FrameCanvasRenderer 在极端负圆角、超大边距和极窄 iOS 画布下安全渲染不崩溃")
    func rendererHandlesExtremeGeometrySafely() {
        var extremeProject = SampleSpec.project
        extremeProject.style.cornerRadiusPx = -50
        extremeProject.style.paddingPx = 9999
        let ciContext = CIContext()

        let img1 = FrameCanvasRenderer.renderFrame(
            sourceUs: 1_000_000,
            outputSize: CGSize(width: 120, height: 68),
            project: extremeProject,
            timeline: SampleSpec.timeline,
            screenImage: nil,
            context: ciContext
        )
        #expect(img1 != nil)

        extremeProject.style.cornerRadiusPx = 500
        extremeProject.style.paddingPx = 0
        // 落在 seg_0003（iosShowcase）的极窄画布测试灵动岛圆角钳制
        let img2 = FrameCanvasRenderer.renderFrame(
            sourceUs: 10_000_000,
            outputSize: CGSize(width: 40, height: 120),
            project: extremeProject,
            timeline: SampleSpec.timeline,
            screenImage: nil,
            context: ciContext
        )
        #expect(img2 != nil)
    }

    @Test("ExportService.validateOutputURL 拒绝目录路径与 media/ 只读目录路径")
    func exportPathValidationBlocksDangerousTargets() throws {
        let root = try makeTempDir("fc-path-guard")
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try SampleGenerator.generate(at: root)
        let pkg = ProjectPackage(root: root)

        let existingDir = root.appendingPathComponent("precious_dir")
        try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)

        #expect(throws: VideoExportError.self) {
            try ExportService.validateOutputURL(existingDir, package: pkg)
        }
        #expect(throws: VideoExportError.self) {
            try ExportService.validateOutputURL(pkg.mediaDirectory.appendingPathComponent("hack.mp4"), package: pkg)
        }
    }

    @Test("导出失败时保留原有成片，成功的临时文件原子替换目标")
    func exportTransactionPreservesPreviousOutput() throws {
        let root = try makeTempDir("fc-export-transaction")
        defer { try? FileManager.default.removeItem(at: root) }
        let outputURL = root.appendingPathComponent("final.mp4")
        let previousBytes = Data("previous export".utf8)
        let completedBytes = Data("completed export".utf8)
        try previousBytes.write(to: outputURL)

        let completedTemp = ExportFileTransaction.temporaryURL(for: outputURL)
        try completedBytes.write(to: completedTemp)
        try ExportFileTransaction.commit(temporaryURL: completedTemp, to: outputURL)
        #expect(try Data(contentsOf: outputURL) == completedBytes)
        #expect(!FileManager.default.fileExists(atPath: completedTemp.path))

        let failedTemp = ExportFileTransaction.temporaryURL(for: outputURL)
        try Data("partial export".utf8).write(to: failedTemp)
        try ExportFileTransaction.discard(
            temporaryURL: failedTemp,
            because: VideoExportError.cancelled
        )
        #expect(try Data(contentsOf: outputURL) == completedBytes)
        #expect(!FileManager.default.fileExists(atPath: failedTemp.path))
    }

    // MARK: - AI Pipeline

    private actor MockLLMProvider: LLMProvider {
        var callCount = 0
        let behavior: @Sendable (Int) throws -> RoughCutSuggestion

        init(behavior: @escaping @Sendable (Int) throws -> RoughCutSuggestion) {
            self.behavior = behavior
        }

        func generateRoughCut(_ request: RoughCutRequest) async throws -> RoughCutSuggestion {
            callCount += 1
            return try behavior(callCount)
        }
    }

    @Test("RoughCutService.runLLMRoughCut 对鉴权/配额错不重试，对格式错自动重试且保留纯 iOS 布局")
    func llmRoughCutRetryPolicyAndIOSLayout() async throws {
        let root = try makeTempDir("fc-llm-test")
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try SampleGenerator.generate(at: root)
        let pkg = ProjectPackage(root: root)

        // 1) 不可重试错误（missingAPIKey）必须只调 1 次即失败
        let authFailProvider = MockLLMProvider { _ in throw LLMError.missingAPIKey }
        await #expect(throws: LLMError.missingAPIKey) {
            _ = try await RoughCutService.runLLMRoughCut(package: pkg, provider: authFailProvider)
        }
        #expect(await authFailProvider.callCount == 1)

        // 2) 可重试错误（invalidResponse）第 1 次失败、第 2 次成功，且保留纯 iOS 工程布局
        var iosProject = try pkg.loadProject()
        iosProject.tracks = [
            Track(id: "t_ios", type: .iosScreen, file: "media/ios_screen.wav", startOffsetUs: 0),
            Track(id: "t_mic", type: .microphone, file: "media/mic.wav", startOffsetUs: 0)
        ]
        try pkg.writeJSON(iosProject, to: pkg.projectJSON)
        try? FileManager.default.removeItem(at: pkg.timelineJSON)

        let retryProvider = MockLLMProvider { attempt in
            if attempt == 1 {
                throw LLMError.invalidResponse("首次格式错误")
            }
            return RoughCutSuggestion(actions: [], summary: "第二次成功")
        }
        let report = try await RoughCutService.runLLMRoughCut(package: pkg, provider: retryProvider)
        #expect(await retryProvider.callCount == 2)
        #expect(report.summary == "第二次成功")
        let saved = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
        #expect(saved.segments.first?.layout == .iosShowcase)
    }

    @Test("OpenAICompatibleLLMClient 拒绝明文 http:// 远程地址防止泄露钥匙串 Key")
    func llmClientBlocksInsecureRemoteHTTP() async {
        let client = OpenAICompatibleLLMClient(
            endpoint: URL(string: "http://evil.example.com/v1/chat/completions")!,
            limiter: LLMUsageLimiter(maxCalls: 5)
        )
        let req = RoughCutRequest(
            sourceDurationUs: 1_000_000,
            transcript: Transcript(language: "zh", model: "test", words: []),
            currentTimeline: SampleSpec.timeline
        )
        do {
            _ = try await client.generateRoughCut(req)
            Issue.record("预期拦截非 HTTPS 远程地址")
        } catch let err as LLMError {
            #expect(err.description.contains("HTTPS"))
        } catch {
            Issue.record("预期 LLMError，实际：\(error)")
        }
    }
}
