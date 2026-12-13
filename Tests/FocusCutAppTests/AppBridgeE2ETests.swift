import Foundation
import Testing

/// 覆盖 AppRuntimeBridge 真实工作区端到端操作链路：开工程、切工程、崩溃恢复、D4 篡改校验、离线粗剪、导出与取消、删工程。
@MainActor
@Suite("AppBridgeE2ETests")
struct AppBridgeE2ETests {

    private func makeWorkspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-bridge-ws-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitUntil(
        timeoutMs: Int = 6_000,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1_000.0)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return condition()
    }

    @Test("AppRuntimeBridge: 发现/打开/切换真实工程、后台渲染预览帧且不卡死在夹具")
    func bridgeOpensAndSwitchesRealProjects() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }

        let projA = ws.appendingPathComponent("Alpha.focuscut", isDirectory: true)
        let projB = ws.appendingPathComponent("Beta.focuscut", isDirectory: true)
        _ = try SampleGenerator.generate(at: projA)
        _ = try SampleGenerator.generate(at: projB)
        _ = try MediaIntegrity.recordChecksums(in: ProjectPackage(root: projA))
        _ = try MediaIntegrity.recordChecksums(in: ProjectPackage(root: projB))

        let bridge = AppRuntimeBridge(workspaceDirectory: ws)
        var openWindowFired = 0
        bridge.onRequestOpenEditorWindow = { openWindowFired += 1 }

        #expect(bridge.projectListModel.projects.count == 2)

        // 打开工程 A
        bridge.openProject(at: projA)
        let openedA = await waitUntil { bridge.editorModel.projectTitle == "Alpha" }
        #expect(openedA)
        #expect(openWindowFired == 1)
        #expect(bridge.editorModel.pipelineMessage == nil)

        // 后台 PreviewRenderWorker 产出了真实合成预览帧
        let gotFrame = await waitUntil { bridge.editorModel.previewFrameImage != nil }
        #expect(gotFrame)

        // 切换到工程 B，editorModel 与 exportModel 同步刷新
        bridge.openProject(at: projB)
        let openedB = await waitUntil { bridge.editorModel.projectTitle == "Beta" }
        #expect(openedB)
        #expect(openWindowFired == 2)
        #expect(bridge.editingPackage?.root.standardizedFileURL == projB.standardizedFileURL)
    }

    @Test("AppRuntimeBridge: 打开崩溃中断工程自动恢复；打开被篡改 media/ 工程报 D4 告警；拒绝 0 时长工程")
    func bridgeCrashRecoveryIntegrityAndZeroDurationGuard() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }

        // 1) 未完成录制工程（state = recording）打开前自动恢复为 ready
        let crashedURL = ws.appendingPathComponent("Crashed.focuscut", isDirectory: true)
        _ = try SampleGenerator.generate(at: crashedURL)
        let crashedPkg = ProjectPackage(root: crashedURL)
        var crashedProj = try crashedPkg.loadProject()
        crashedProj.state = .recording
        crashedProj.sourceDurationUs = 0
        try crashedPkg.writeJSON(crashedProj, to: crashedPkg.projectJSON)

        let bridge = AppRuntimeBridge(workspaceDirectory: ws)
        bridge.openProject(at: crashedURL)
        let recovered = await waitUntil { bridge.editorModel.projectTitle == "Crashed" }
        #expect(recovered)
        #expect(try crashedPkg.loadProject().state == .ready)

        // 2) 篡改 media/mic.wav 后再次打开，触发 D4 完整性告警
        let micURL = crashedPkg.mediaDirectory.appendingPathComponent("mic.wav")
        var bytes = try Data(contentsOf: micURL)
        bytes[bytes.count - 1] ^= 0xFF
        try bytes.write(to: micURL)

        bridge.openProject(at: crashedURL)
        let sawWarning = await waitUntil {
            bridge.editorModel.pipelineMessage?.contains("完整性") == true
        }
        #expect(sawWarning)

        // 3) 0 时长已就绪损坏工程拒绝打开并报错
        let brokenURL = ws.appendingPathComponent("ZeroDur.focuscut", isDirectory: true)
        let brokenPkg = ProjectPackage(root: brokenURL)
        try FileManager.default.createDirectory(at: brokenPkg.dataDirectory, withIntermediateDirectories: true)
        var zeroProj = SampleSpec.project
        zeroProj.sourceDurationUs = 0
        try brokenPkg.writeJSON(zeroProj, to: brokenPkg.projectJSON)

        bridge.openProject(at: brokenURL)
        let sawError = await waitUntil {
            bridge.projectListModel.errorMessage?.contains("时长为 0") == true
        }
        #expect(sawError)
    }

    @Test("AppRuntimeBridge: 真实工程执行离线去静音 + 撤销、真实 FCPXML/MP4 导出、取消导出不翻红错")
    func bridgeOfflineCutExportAndCancel() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }

        let projURL = ws.appendingPathComponent("Pipeline.focuscut", isDirectory: true)
        _ = try SampleGenerator.generate(at: projURL)
        let pkg = ProjectPackage(root: projURL)
        // 缩短时长为 3 秒让 MP4 导出测试 1 秒内跑完
        let wave = SyntheticAudio.render(SyntheticAudioSpec(
            durationUs: 3_000_000,
            startOffsetUs: 0,
            silences: [TimeRange(startUs: 1_000_000, endUs: 2_100_000)]
        ))
        try wave.encoded().write(to: pkg.mediaDirectory.appendingPathComponent("mic.wav"))
        var proj = try pkg.loadProject()
        proj.sourceDurationUs = 3_000_000
        try pkg.writeJSON(proj, to: pkg.projectJSON)
        let baseTimeline = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 3_000_000, status: .keep, layout: .macWithPip)
        ])
        try pkg.writeJSON(baseTimeline, to: pkg.timelineJSON)
        // 写入与 3 秒波形对齐的文稿（保留词在有声段内，1.0s-2.1s 为长静音）
        let alignedTranscript = Transcript(
            language: "zh",
            model: "test",
            words: [
                Word(text: "开场", startUs: 200_000, endUs: 800_000, confidence: 0.95),
                Word(text: "结尾", startUs: 2_300_000, endUs: 2_800_000, confidence: 0.95)
            ],
            silences: [Silence(startUs: 1_000_000, endUs: 2_100_000)]
        )
        try pkg.writeJSON(alignedTranscript, to: pkg.transcriptJSON)
        let beforeCutBytes = try Data(contentsOf: pkg.timelineJSON)
        _ = try MediaIntegrity.recordChecksums(in: pkg)

        let bridge = AppRuntimeBridge(workspaceDirectory: ws)
        bridge.openProject(at: projURL)
        #expect(await waitUntil { bridge.editorModel.projectTitle == "Pipeline" })

        // 1) 一键离线去静音并验证可撤销还原
        bridge.editorModel.requestOfflineSilenceCut()
        #expect(bridge.editorModel.timeline.segments.contains { $0.status == .cut })
        #expect(bridge.editorModel.canUndo)
        bridge.editorModel.undo()
        #expect(try Data(contentsOf: pkg.timelineJSON) == beforeCutBytes)

        // 2) FCPXML 导出
        bridge.exportModel.spec = .fcpxml
        bridge.exportModel.start()
        #expect(await waitUntil { bridge.exportModel.phase == .finished })
        let xmlURL = try #require(bridge.exportModel.outputFileURL)
        #expect(FileManager.default.fileExists(atPath: xmlURL.path))

        // 3) MP4 导出中途取消：状态必须停在 .idle，绝不翻成 .failed
        bridge.exportModel.spec = .hd1080
        bridge.exportModel.start()
        try? await Task.sleep(nanoseconds: 40_000_000)
        bridge.exportModel.cancel()
        #expect(bridge.exportModel.phase == .idle)
        // 等取消异步收尾确认不会被旧任务写回 .failed
        try? await Task.sleep(nanoseconds: 250_000_000)
        #expect(bridge.exportModel.phase == .idle)

        // D4：全程 media/ SHA-256 逐字节未变
        try MediaIntegrity.verify(in: pkg)
    }

    @Test("AppRuntimeBridge: 删除当前打开工程后清空编辑状态，后续改样式不在磁盘复活残缺文件夹")
    func bridgeDeleteOpenProjectDoesNotResurrectDirectory() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }

        let projURL = ws.appendingPathComponent("ToDelete.focuscut", isDirectory: true)
        _ = try SampleGenerator.generate(at: projURL)

        let bridge = AppRuntimeBridge(workspaceDirectory: ws)
        bridge.openProject(at: projURL)
        #expect(await waitUntil { bridge.editorModel.projectTitle == "ToDelete" })

        let summary = try #require(bridge.projectListModel.projects.first { $0.name == "ToDelete" })
        bridge.projectListModel.remove(summary.id)

        #expect(!FileManager.default.fileExists(atPath: projURL.path))
        #expect(bridge.editingPackage == nil)

        // 后续在仍打开的剪辑台改样式，绝不能在磁盘重新创建残缺 ToDelete.focuscut
        bridge.editorModel.updateStyle { $0.paddingPx = 96 }
        #expect(!FileManager.default.fileExists(atPath: projURL.path))
    }

    @Test("ShotRenderer: 原生界面 14 个页面状态均可构造")
    func shotRendererConstructsAll14States() {
        var total = 0
        for tokens in DesignTokens.all {
            let shots = ShotRenderer.shots(for: tokens)
            #expect(shots.count == 14)
            total += shots.count
        }
        #expect(total == 14)
    }
}
