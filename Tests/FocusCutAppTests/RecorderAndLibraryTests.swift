import Foundation
import Testing

/// 覆盖最新 P0/P1 核心工作流：多设备/规格/软磁盘绕过、缩放调长与焦点拾取、拖拽连选与改字、导出目标、工程重命名与废纸篓。
@MainActor
@Suite("RecorderAndLibraryTests")
struct RecorderAndLibraryTests {

    private func makeWorkspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-p1-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("RecorderModel: 多设备同步选择、画质规格切换与软磁盘警告放行及 500MB 底线拦截")
    func recorderDeviceCatalogQualityAndSoftDiskBypass() {
        let perms = Fixtures.recorder(allSelected: true).permissions
        let sources = [
            RecorderModel.Source(id: "mac", kind: .macScreen, device: "主屏", isSelected: true, availability: .available),
            RecorderModel.Source(id: "cam", kind: .camera, device: "Cam A", isSelected: false, availability: .available),
            RecorderModel.Source(id: "mic", kind: .microphone, device: "Mic A", isSelected: true, availability: .available)
        ]

        // 700MB 可用空间：高于 500MB 底线，但低于 10 分钟预检需求，应先软警告，再允许绕过
        let softWarnModel = RecorderModel(sources: sources, permissions: perms, availableDiskBytes: 700_000_000)
        // 录制默认不自动内录系统声音（避免外放回声），用户显式开启后生效
        #expect(softWarnModel.captureSystemAudio == false)
        softWarnModel.captureSystemAudio = true
        #expect(softWarnModel.captureSystemAudio == true)
        softWarnModel.syncDeviceCatalog(
            displays: [DeviceChoice(id: "1", name: "Built-in"), DeviceChoice(id: "2", name: "Studio Display")],
            windows: [WindowDescriptor(id: 88, title: "Safari", appName: "Safari", bundleID: nil)],
            ios: [],
            cameras: [DeviceChoice(id: "c1", name: "FaceTime"), DeviceChoice(id: "c2", name: "DeskView")],
            microphones: [DeviceChoice(id: "m1", name: "Built-in Mic"), DeviceChoice(id: "m2", name: "USB PodMic")]
        )
        softWarnModel.selectDevice(id: "2", for: .macScreen)
        softWarnModel.selectDevice(id: "m2", for: .microphone)
        #expect(softWarnModel.selectedDeviceID(for: .macScreen) == "2")
        #expect(softWarnModel.sources.first(where: { $0.kind == .macScreen })?.device == "Studio Display")
        #expect(softWarnModel.sources.first(where: { $0.kind == .microphone })?.device == "USB PodMic")

        softWarnModel.recordingQuality = .hd1080p60
        #expect(softWarnModel.recordingQuality.canvas == Canvas(width: 1920, height: 1080, fps: 60))
        softWarnModel.preflightDurationMinutes = 30
        #expect(softWarnModel.requiredDiskBytes == softWarnModel.estimatedBytesPerMinute * 30)

        var startFired = 0
        softWarnModel.onStartRecording = { startFired += 1 }
        softWarnModel.start()
        guard case .blocked(.diskInsufficient) = softWarnModel.phase else {
            Issue.record("低于预检容量时应先进入磁盘预警")
            return
        }
        #expect(softWarnModel.canBypassDiskWarning)
        softWarnModel.startBypassingDiskWarning()
        #expect(startFired == 1)

        // 300MB 可用空间：低于 500MB 硬底线，不允许绕过
        let hardBlockModel = RecorderModel(sources: sources, permissions: perms, availableDiskBytes: 300_000_000)
        hardBlockModel.start()
        #expect(!hardBlockModel.canBypassDiskWarning)
        hardBlockModel.startBypassingDiskWarning()
        guard case .blocked(.diskInsufficient) = hardBlockModel.phase else {
            Issue.record("低于 500MB 硬底线时不得允许绕过")
            return
        }
    }

    @Test("EditorModel: 缩放边缘调长钳制、点击画面设焦点、范围选词与单字订正写盘")
    func editorZoomResizeTargetPickRangeSelectionAndRenameWord() throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }
        let pkgRoot = ws.appendingPathComponent("EditTest.focuscut", isDirectory: true)
        _ = try SampleGenerator.generate(at: pkgRoot)
        let pkg = ProjectPackage(root: pkgRoot)
        let project = try pkg.loadProject()
        let timeline = try JSONDecoder().decode(Timeline.self, from: try pkg.loadTimelineData())
        let transcript = try pkg.loadTranscript()

        let editor = EditorModel(project: project, timeline: timeline, transcript: transcript, package: pkg)

        // 先添加一个缩放，再测试边缘调长受所属 keep 段与 300ms 最小时长约束
        let keepSeg = editor.timeline.segments.first { $0.status == .keep }!
        editor.playheadUs = keepSeg.sourceStartUs + min(500_000, keepSeg.range.durationUs / 2)
        editor.addZoomAtPlayhead(scale: 1.8)
        let zoomID = try #require(editor.selectedZoomID)
        let beforeTimeline = editor.timeline

        editor.previewResizeZoom(id: zoomID, newStartUs: keepSeg.sourceStartUs - 500_000, newEndUs: nil)
        let resizedZoom = try #require(editor.timeline.zooms.first(where: { $0.id == zoomID }))
        #expect(resizedZoom.sourceStartUs >= keepSeg.sourceStartUs)
        editor.previewResizeZoom(id: zoomID, newStartUs: nil, newEndUs: resizedZoom.sourceStartUs + 50_000)
        let minZoom = try #require(editor.timeline.zooms.first(where: { $0.id == zoomID }))
        #expect(minZoom.range.durationUs >= 300_000)
        editor.commitZoomDrag(from: beforeTimeline)
        #expect(editor.canUndo)

        // 画布拾取焦点
        editor.isPickingZoomTarget = true
        editor.setActiveZoomTarget(point: TargetPoint(x: 0.25, y: 0.75))
        #expect(!editor.isPickingZoomTarget)
        let updatedZoom = try #require(editor.timeline.zooms.first(where: { $0.id == zoomID }))
        #expect(abs(updatedZoom.targetPoint.x - 0.25) < 0.001)
        #expect(abs(updatedZoom.targetPoint.y - 0.75) < 0.001)

        // 拖拽划选支持正向/反向下标，右键单字改字立刻写盘
        #expect(!editor.words.isEmpty)
        if editor.words.count >= 4 {
            editor.selectWordRange(from: 3, to: 1)
            #expect(editor.selectedWordRange == 1..<4)
        }
        editor.renameWord(at: 0, to: "FocusCut改")
        #expect(editor.words[0].text == "FocusCut改")
        let diskTranscript = try pkg.loadTranscript()
        #expect(diskTranscript.words[0].text == "FocusCut改")
    }

    @Test("ExportModel 与 AppRuntimeBridge: 导出目标路径、工程重命名、波形加载与移入废纸篓")
    func exportDestinationAndProjectRenameTrashAndWaveform() async throws {
        let exportModel = ExportModel(timelineDurationUs: 5_000_000)
        let desktopMP4 = URL(fileURLWithPath: "/tmp/out.mp4")
        exportModel.updateDestinationURL(desktopMP4)
        #expect(exportModel.destinationURL == desktopMP4)
        exportModel.spec = .fcpxml
        #expect(exportModel.spec.fileExtension == "fcpxml")
        #expect(exportModel.destinationURL?.pathExtension == "fcpxml")
        #expect(exportModel.destinationDisplayPath == "out.fcpxml")

        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }
        let projURL = ws.appendingPathComponent("BeforeName.focuscut", isDirectory: true)
        _ = try SampleGenerator.generate(at: projURL)
        _ = try MediaIntegrity.recordChecksums(in: ProjectPackage(root: projURL))

        let bridge = AppRuntimeBridge(workspaceDirectory: ws)
        #expect(bridge.projectListModel.projects.count == 1)

        // 重命名工程
        let renamedOK = bridge.renameProject(at: projURL, to: "AfterName")
        #expect(renamedOK)
        let renamedURL = ws.appendingPathComponent("AfterName.focuscut", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: projURL.path))
        #expect(FileManager.default.fileExists(atPath: renamedURL.path))
        #expect(bridge.projectListModel.projects.first?.name == "AfterName")

        // 打开工程并确认异步真实波形桶填充
        bridge.openProject(at: renamedURL)
        let deadline = Date().addingTimeInterval(4.0)
        while bridge.editorModel.waveformBins.isEmpty && Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(!bridge.editorModel.waveformBins.isEmpty)

        // 删除工程（优先移到废纸篓，临时目录不可移则回退删除）
        let deleted = bridge.moveProjectToTrash(renamedURL)
        #expect(deleted)
        #expect(!FileManager.default.fileExists(atPath: renamedURL.path))
        #expect(bridge.projectListModel.projects.isEmpty)
    }

    @Test("PreviewAudioPlayer: 严格按 startOffsetUs 门控起播时间，杜绝起录时间差导致的双音前后错位回声")
    func previewAudioPlayerRespectsTrackOffsetsStrictly() {
        let micOffsetUs: Int64 = 601_673
        let durationUs: Int64 = 10_000_000

        // 早于起录偏移时必须保持暂停（nil），绝不允许钳位到 0 抢跑
        #expect(PreviewAudioPlayer.mediaTimeUs(forSourceUs: 0, offsetUs: micOffsetUs, durationUs: durationUs) == nil)
        #expect(PreviewAudioPlayer.mediaTimeUs(forSourceUs: 175_297, offsetUs: micOffsetUs, durationUs: durationUs) == nil)
        #expect(PreviewAudioPlayer.mediaTimeUs(forSourceUs: micOffsetUs - 1, offsetUs: micOffsetUs, durationUs: durationUs) == nil)

        // 到达并超过 startOffsetUs 后返回精确相对媒体时间
        #expect(PreviewAudioPlayer.mediaTimeUs(forSourceUs: micOffsetUs, offsetUs: micOffsetUs, durationUs: durationUs) == 0)
        #expect(PreviewAudioPlayer.mediaTimeUs(forSourceUs: micOffsetUs + 500_000, offsetUs: micOffsetUs, durationUs: durationUs) == 500_000)

        // 播完轨道末尾后返回 nil 停播
        #expect(PreviewAudioPlayer.mediaTimeUs(forSourceUs: micOffsetUs + durationUs, offsetUs: micOffsetUs, durationUs: durationUs) == nil)
    }

    @Test("RecorderModel: 录前画面/人像预设无损透传给初始工程样式，且悬浮小窗模式切换正常")
    func recorderPreviewStyleTransfersToInitialStyle() {
        let model = Fixtures.recorder(allSelected: true)
        model.previewWallpaper = "gradient_warm"
        model.previewPortraitMode = "circle"
        model.previewPortraitShape = "rounded_rect"
        model.previewPortraitCorner = "center_left"
        model.previewPortraitScale = 0.45
        model.previewPortraitMirrored = true
        model.showFloatingPreviewHUD = false
        model.floatingPreviewMode = .portraitOnly

        let style = model.buildInitialStyle(
            includeCamera: true,
            includeIOS: false,
            hideSystemCursor: true,
            recordKeystrokes: true
        )
        #expect(style.wallpaper == "gradient_warm")
        #expect(style.portraitMode == "circle")
        #expect(style.portraitShape == "rounded_rect")
        #expect(style.portraitCorner == "center_left")
        #expect(abs(style.portraitScale - 0.45) < 0.001)
        #expect(style.portraitMirrored == true)
        #expect(!model.showFloatingPreviewHUD)
        #expect(model.floatingPreviewMode == .portraitOnly)

        // 未启用摄像头时强制关闭人像层
        let noCamStyle = model.buildInitialStyle(
            includeCamera: false,
            includeIOS: true,
            hideSystemCursor: false,
            recordKeystrokes: false
        )
        #expect(noCamStyle.portraitMode == "off")
        #expect(noCamStyle.iosBezelEnabled == true)
        #expect(noCamStyle.cursorEnabled == false)
    }

    @Test("RecorderModel: 一键切换录屏 / 人像单轨口播 / 纯口播模式及无屏样式防误叠光标")
    func recorderModePresetsAndNonScreenStyle() {
        let model = Fixtures.recorder(allSelected: true)
        #expect(model.recordingMode == .screen)

        model.applyRecordingMode(.cameraOnly)
        #expect(model.recordingMode == .cameraOnly)
        #expect(model.canStart)
        #expect(!model.isMacScreenSelected && !model.isIOSScreenSelected)
        #expect(model.isCameraSelected && model.isMicrophoneSelected)

        // 人像单轨模式下即使先前把人像设成 off，也自动兜底为原始画面（circle）并关闭光标/按键叠层
        model.previewPortraitMode = PortraitModeOption.off.rawValue
        let camStyle = model.buildInitialStyle(
            includeScreen: false,
            includeCamera: true,
            includeIOS: false,
            hideSystemCursor: true,
            recordKeystrokes: true
        )
        #expect(camStyle.portraitMode == PortraitModeOption.circle.rawValue)
        #expect(!camStyle.cursorEnabled && !camStyle.clickEffectEnabled && !camStyle.keystrokeOverlayEnabled)

        model.applyRecordingMode(.audioOnly)
        #expect(model.recordingMode == .audioOnly)
        #expect(model.canStart)
        #expect(!model.isCameraSelected && model.isMicrophoneSelected)

        let exportModel = ExportModel(timelineDurationUs: 60_000_000)
        exportModel.spec = .wav
        #expect(exportModel.supportsAudioLoudness)
        #expect(exportModel.estimatedBytes > 0)
    }

    @Test("RoughCutService 离线去静音非破坏、LLM 剥离围栏并回传报错、renameWord 支持撤销与预览刷新")
    func roughCutNonDestructiveLLMRetryAndEditorFixes() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }
        let pkg = ProjectPackage(root: ws.appendingPathComponent("audit.focuscut", isDirectory: true))
        _ = try SampleGenerator.generate(at: pkg.root)

        let project = try pkg.loadProject()
        let baseTimeline = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
        let micTrack = try #require(project.tracks.first { $0.type == .microphone })
        let micWithLongSilence = SyntheticAudio.render(SyntheticAudioSpec(
            sampleRate: SampleSpec.sampleRate,
            bitsPerSample: SampleSpec.bitsPerSample,
            durationUs: SampleSpec.sourceDurationUs,
            startOffsetUs: 0,
            silences: SampleSpec.silences + [TimeRange(startUs: 10_000_000, endUs: 12_000_000)]
        ))
        try micWithLongSilence.encoded().write(to: pkg.trackURL(micTrack))

        let transcript = Transcript(language: "zh", model: "test", words: [
            Word(text: "原词", startUs: 3_100_000, endUs: 3_700_000, confidence: 0.95),
            Word(text: "尾词", startUs: project.sourceDurationUs - 10_000, endUs: project.sourceDurationUs + 80_000, confidence: 0.95)
        ])
        try pkg.writeJSON(transcript, to: pkg.transcriptJSON)

        // 离线去静音真正切除 [10s, 12s] 新长静音时，应保留原有 seg_0002、iosShowcase 与 zooms
        let silenceReport = try RoughCutService.runOfflineSilenceCut(package: pkg)
        let afterSilence = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
        #expect(afterSilence.zooms == baseTimeline.zooms)
        #expect(afterSilence.segments.contains { $0.layout == .iosShowcase })
        #expect(afterSilence.segments.contains { $0.status == .cut && $0.sourceStartUs == 3_250_000 })
        #expect(afterSilence.segments.contains { $0.status == .cut && $0.sourceStartUs >= 10_000_000 && $0.sourceEndUs <= 12_000_000 })
        #expect(silenceReport.mode == "offline_silence")
        let totalCuts = afterSilence.segments.filter { $0.status == .cut }.count
        let secondReport = try RoughCutService.runOfflineSilenceCut(package: pkg)
        #expect(secondReport.cutCount == totalCuts && totalCuts >= 2)

        // Markdown 围栏剥离
        let fenced = "```json\n{\"summary\":\"ok\",\"actions\":[]}\n```"
        #expect(OpenAICompatibleLLMClient.stripMarkdownJSONFence(fenced) == "{\"summary\":\"ok\",\"actions\":[]}")

        // LLM 重试回传上次错误且撤销可恢复文稿修正
        actor CapturingProvider: LLMProvider {
            var seen: [String] = []
            func generateRoughCut(_ request: RoughCutRequest) async throws -> RoughCutSuggestion {
                seen.append(request.instructions)
                if seen.count == 1 {
                    throw LLMError.invalidResponse("BAD_SCHEMA_MARKER")
                }
                return RoughCutSuggestion(actions: [.replaceText(wordIndex: 0, corrected: "新词")], summary: "ok")
            }
        }
        let provider = CapturingProvider()
        _ = try await RoughCutService.runLLMRoughCut(package: pkg, provider: provider)
        let prompts = await provider.seen
        #expect(prompts.count == 2)
        #expect(prompts[1].contains("BAD_SCHEMA_MARKER"))
        #expect(try pkg.loadTranscript().words[0].text == "新词")

        // renameWord 触发预览刷新并纳入撤销/重做栈
        let editor = EditorModel(project: project, timeline: afterSilence, transcript: try pkg.loadTranscript(), package: pkg)
        var notifyCount = 0
        editor.onPlayheadOrStyleChanged = { notifyCount += 1 }
        editor.renameWord(at: 0, to: "再改")
        #expect(notifyCount == 1)
        #expect(try pkg.loadTranscript().words[0].text == "再改")
        editor.undo()
        #expect(editor.words[0].text == "新词")
        #expect(try pkg.loadTranscript().words[0].text == "新词")
        editor.redo()
        #expect(editor.words[0].text == "再改")

        // segmentIndex 按钳制后的词中点匹配（词 0 startUs 在 seg_0001、中点在 seg_0002；词 1 尾漂移超出总时长）
        #expect(editor.segmentIndex(containingWordAt: 0) == 1)
        #expect(editor.segmentIndex(containingWordAt: 1) == afterSilence.segments.count - 1)
        editor.style.cursorIdleFadeEnabled = true
        let idleEvents = [MouseEvent(tUs: 0, type: .move, x: 0.2, y: 0.2)]
        let fadedEditor = EditorModel(project: editor.projectWithCurrentStyle, timeline: afterSilence, transcript: editor.transcript, mouseEvents: idleEvents)
        #expect((fadedEditor.cursorState(atUs: 5_000_000)?.opacity ?? 1.0) == 0.0)
    }

    @Test("RecordingSession: 仅有 includeIOSScreen 但无设备 ID 时拒绝启动而不写幽灵轨道")
    func recordingSessionRejectsMissingIOSDeviceID() async throws {
        let ws = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws) }
        let session = RecordingSession()
        let req = RecordingRequest(
            packageRoot: ws.appendingPathComponent("no-ios.focuscut"),
            configuration: CaptureConfiguration(),
            includeMacScreen: false,
            includeIOSScreen: true,
            includeCamera: false,
            includeMicrophone: false
        )
        do {
            _ = try await session.start(req) {}
            Issue.record("预期抛出 noTracksSelected")
        } catch RecordingSession.SessionError.noTracksSelected {
            // 符合预期
        }
    }
}
