import Foundation
import Testing

/// 覆盖 App 核心交互与操作逻辑：录制器状态机、剪辑台删词/拖拽/交错撤销、导出与工程列表。
@MainActor
@Suite("AppStateLogicTests")
struct AppStateLogicTests {

    private func makeTempPackage(prefix: String) throws -> ProjectPackage {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString).focuscut")
        _ = try SampleGenerator.generate(at: root)
        return ProjectPackage(root: root)
    }

    // MARK: - RecorderModel 操作逻辑

    @Test("RecorderModel: 选源、空源拦截、权限预检、磁盘预检、暂停/恢复/收尾完整状态机")
    func recorderFullStateMachine() {
        let model = Fixtures.recorder(allSelected: true)
        #expect(model.canStart)
        #expect(model.emptyHint == nil)

        // 被占用的采集源不能被勾选
        model.toggle("src_mic_bt")
        #expect(model.sources.first(where: { $0.id == "src_mic_bt" })?.isSelected == false)

        // 取消全部采集源后禁止开录并提示
        for id in ["src_mac", "src_ios", "src_cam", "src_mic"] { model.toggle(id) }
        #expect(!model.canStart)
        #expect(model.emptyHint == "至少选择一个采集源")

        // 重新勾回 Mac 屏幕，配置窗口与排除窗口
        model.toggle("src_mac")
        model.selectCaptureWindow(id: 42, title: "Xcode")
        model.toggleExcludedWindow(101)
        #expect(model.scopeSummary.contains("Xcode"))
        #expect(model.scopeSummary.contains("已排除 1 个窗口"))
        model.toggleExcludedWindow(101)
        #expect(!model.scopeSummary.contains("已排除"))

        // 模拟真实采集回调：start 停在 .preflight，confirmRecordingStarted 后进 .recording
        var startCalled = 0
        var pauseCalled = 0
        var resumeCalled = 0
        var stopCalled = 0
        model.onStartRecording = { startCalled += 1 }
        model.onPauseRecording = { pauseCalled += 1 }
        model.onResumeRecording = { resumeCalled += 1 }
        model.onStopRecording = { stopCalled += 1 }

        model.start()
        #expect(startCalled == 1)
        #expect(model.phase == .preflight)
        #expect(!model.canStart)

        model.confirmRecordingStarted()
        #expect(model.phase == .recording)
        #expect(model.phase.isRecordingOrPaused)
        #expect(model.phase.isActiveSession)

        model.updateRecordedDuration(3_500_000)
        #expect(model.recordedDurationUs == 3_500_000)

        model.pause()
        #expect(pauseCalled == 1)
        #expect(model.phase == .paused)

        model.resume()
        #expect(resumeCalled == 1)
        #expect(model.phase == .recording)

        model.stop()
        #expect(stopCalled == 1)
        #expect(model.phase == .finalizing)
        // 收尾期仍属于活跃录制会话，菜单栏不切回选源列表
        #expect(model.phase.isActiveSession)
        #expect(!model.phase.isRecordingOrPaused)

        model.finishFinalizing()
        #expect(model.phase == .idle)
        #expect(model.recordedDurationUs == 0)
    }

    @Test("RecorderModel: 磁盘不足拦截与 dismissBlock 恢复待命")
    func recorderDiskPreflightAndDismiss() {
        let model = Fixtures.recorder(availableDiskBytes: SkeletonPlaceholders.insufficientDiskBytes)
        model.start()
        guard case .blocked(.diskInsufficient(let req, let avail)) = model.phase else {
            Issue.record("预期磁盘不足拦截，实际：\(model.phase)")
            return
        }
        #expect(req > avail)
        model.dismissBlock()
        #expect(model.phase == .idle)
    }

    @Test("RecorderModel: 热插拔 syncDevices 动态解锁新接设备并取消已拔出设备勾选")
    func recorderHotPlugSyncDevices() {
        let sources: [RecorderModel.Source] = [
            .init(id: "src_mac", kind: .macScreen, device: "主显示器", isSelected: true, availability: .available),
            .init(id: "src_ios", kind: .iosScreen, device: nil, isSelected: false, availability: .unavailable("未连接")),
            .init(id: "src_cam", kind: .camera, device: "FaceTime HD", isSelected: true, availability: .available),
            .init(id: "src_mic", kind: .microphone, device: nil, isSelected: false, availability: .unavailable("未连接"))
        ]
        let model = RecorderModel(sources: sources, permissions: Fixtures.permissions())

        // 插入 iPad 和 Shure MV7，同时拔掉摄像头
        model.syncDevices(ios: "iPad Pro", camera: nil, microphone: "Shure MV7")

        let ios = model.sources.first { $0.kind == .iosScreen }
        #expect(ios?.isSelectable == true)
        #expect(ios?.device == "iPad Pro")
        model.toggle("src_ios")
        #expect(model.sources.first { $0.kind == .iosScreen }?.isSelected == true)

        let cam = model.sources.first { $0.kind == .camera }
        #expect(cam?.isSelectable == false)
        #expect(cam?.isSelected == false)

        let mic = model.sources.first { $0.kind == .microphone }
        #expect(mic?.isSelectable == true)
        #expect(mic?.isSelected == true)
    }

    // MARK: - EditorModel 核心操作逻辑

    @Test("EditorModel: 单段新录工程选中口误词删词 → 精准切片、清理落入删段的缩放、不误删整片且可撤销")
    func editorCutSelectionSplitsSingleSegmentWithZooms() throws {
        let pkg = try makeTempPackage(prefix: "fc-cut-sel")
        defer { try? FileManager.default.removeItem(at: pkg.root) }

        let project = try pkg.loadProject()
        let singleSegTimeline = Timeline(
            segments: [
                Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: project.sourceDurationUs, status: .keep, layout: .macWithPip)
            ],
            zooms: [
                // 落在被删口误内的缩放应自动剔除
                Zoom(id: "zoom_in_cut", sourceStartUs: 3_700_000, sourceEndUs: 5_000_000, targetPoint: TargetPoint(x: 0.4, y: 0.4), scale: 1.6),
                // 落在保留区间的缩放应完整保留
                Zoom(id: "zoom_safe", sourceStartUs: 12_000_000, sourceEndUs: 14_000_000, targetPoint: TargetPoint(x: 0.7, y: 0.6), scale: 1.8)
            ]
        )
        try pkg.writeJSON(singleSegTimeline, to: pkg.timelineJSON)
        let beforeBytes = try Data(contentsOf: pkg.timelineJSON)

        let model = EditorModel(
            project: project,
            timeline: singleSegTimeline,
            transcript: Fixtures.editorTranscript(),
            package: pkg
        )

        // 选中 "嗯"(6) 到 "那个"(9) 四个口误词并执行剪除
        model.select(wordAt: 6, extend: false)
        model.select(wordAt: 9, extend: true)
        #expect(model.selectedWordRange == 6..<10)
        model.cutSelection()

        #expect(model.validationErrors.isEmpty)
        #expect(model.selectedWordRange == nil)
        #expect(model.canUndo)
        #expect(model.timeline.segments.count >= 3)
        #expect(model.timeline.segments.contains { $0.status == .cut })
        // 保留词 0("今天") 和 14("然后") 不被剪掉
        #expect(!model.isWordCut(0))
        #expect(!model.isWordCut(14))
        // 落在删段的缩放已清理，安全缩放保留
        #expect(!model.timeline.zooms.contains { $0.id == "zoom_in_cut" })
        #expect(model.timeline.zooms.contains { $0.id == "zoom_safe" })

        // 撤销后磁盘 timeline.json 逐字节还原
        model.undo()
        #expect(try Data(contentsOf: pkg.timelineJSON) == beforeBytes)
    }

    @Test("EditorModel: 交错执行时间线/样式修改 (T1 -> S1 -> T2) 后按严格逆序撤销重做，且双文件同步落盘")
    func editorInterleavedTimelineAndStyleUndoRedo() throws {
        let pkg = try makeTempPackage(prefix: "fc-interleaved")
        defer { try? FileManager.default.removeItem(at: pkg.root) }

        let project = try pkg.loadProject()
        let initialTimeline = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
        let t0Bytes = try Data(contentsOf: pkg.timelineJSON)
        let s0 = project.style

        let model = EditorModel(
            project: project,
            timeline: initialTimeline,
            transcript: Fixtures.editorTranscript(),
            package: pkg
        )
        #expect(!model.canUndo)

        // T1: 切换 seg_0001 布局为 iosShowcase
        model.toggleLayout(segmentID: "seg_0001")
        let t1Bytes = try Data(contentsOf: pkg.timelineJSON)
        #expect(t1Bytes != t0Bytes)
        #expect(model.canUndo)

        // S1: 更改壁纸和圆角
        model.updateStyle { $0.wallpaper = "gradient_warm"; $0.cornerRadiusPx = 32 }
        let s1 = model.style
        #expect(try pkg.loadProject().style == s1)

        // T2: 切换 seg_0003 布局为 macWithPip
        model.toggleLayout(segmentID: "seg_0003")
        let t2Bytes = try Data(contentsOf: pkg.timelineJSON)
        #expect(t2Bytes != t1Bytes)

        // 无变化提交不应污染撤销栈或重做栈
        model.updateStyle { $0.wallpaper = "gradient_warm" }

        // 第 1 次撤销：撤销 T2 -> 磁盘 timeline 回到 T1，样式仍是 S1
        model.undo()
        #expect(try Data(contentsOf: pkg.timelineJSON) == t1Bytes)
        #expect(model.style == s1)
        #expect(model.canRedo)

        // 第 2 次撤销：撤销 S1 -> 样式回到 S0 并真实写盘到 project.json，timeline 保持 T1
        model.undo()
        #expect(model.style == s0)
        #expect(try pkg.loadProject().style == s0)
        #expect(try Data(contentsOf: pkg.timelineJSON) == t1Bytes)

        // 第 3 次撤销：撤销 T1 -> timeline 回到初始 T0 逐字节一致
        model.undo()
        #expect(try Data(contentsOf: pkg.timelineJSON) == t0Bytes)
        #expect(!model.canUndo)

        // 连续 3 次重做应完整复原 T1 -> S1(落盘) -> T2
        model.redo()
        #expect(try Data(contentsOf: pkg.timelineJSON) == t1Bytes)
        model.redo()
        #expect(model.style == s1)
        #expect(try pkg.loadProject().style == s1)
        model.redo()
        #expect(try Data(contentsOf: pkg.timelineJSON) == t2Bytes)
        #expect(!model.canRedo)
    }

    @Test("EditorModel: 拖拽缩放块钳制在 keep 段内且整次拖拽只落 1 条快照；滑块拖拽同理")
    func editorDragSingleSnapshotAndKeepClamping() throws {
        let pkg = try makeTempPackage(prefix: "fc-drag")
        defer { try? FileManager.default.removeItem(at: pkg.root) }

        let project = try pkg.loadProject()
        let timeline = try JSONDecoder().decode(Timeline.self, from: pkg.loadTimelineData())
        let model = EditorModel(project: project, timeline: timeline, transcript: Fixtures.editorTranscript(), package: pkg)

        // 模拟 60 次拖拽缩放块并试图拖进 seg_0002（cut 段 [3.25s, 8.3s)）
        let originTimeline = model.timeline
        let zoomID = originTimeline.zooms[0].id
        for step in 1...60 {
            model.previewNudgeZoom(id: zoomID, toStartUs: Int64(step) * 80_000)
        }
        model.commitZoomDrag(from: originTimeline)

        #expect(model.validationErrors.isEmpty)
        #expect(try model.snapshotStore?.listSnapshots().count == 1)

        // 模拟 30 次滑块拖动，结束时只产生 1 条撤销记录
        let originStyle = model.style
        for px in stride(from: 4, through: 60, by: 2) {
            model.previewStyle { $0.paddingPx = px }
        }
        model.commitStyleDrag(from: originStyle)
        #expect(model.style.paddingPx == 60)
        #expect(try pkg.loadProject().style.paddingPx == 60)
        // 撤销 2 步即可全部退回（1 步样式 + 1 步缩放）
        model.undo()
        #expect(model.style == originStyle)
        model.undo()
        #expect(model.timeline == originTimeline)
        #expect(!model.canUndo)
    }

    @Test("EditorModel: 内存去静音遵循 autoCutMinSilenceUs (900ms)，不误切 500ms 短停顿且保留既有剪辑；纯 iOS 工程恢复段用 iosShowcase")
    func editorOfflineThresholdAndIOSRestoreLayout() {
        let model = Fixtures.editor()
        let beforeTimeline = model.timeline
        // SampleSpec 静音仅 500ms/600ms，均小于 900ms，应保留原有 seg_0002 剪辑与 seg_0003 iosShowcase 布局
        model.applyOfflineSilenceCutInMemory()
        #expect(model.timeline == beforeTimeline)

        // 纯 iOS 工程恢复 cut 段应赋予 .iosShowcase
        var iosProject = SampleSpec.project
        iosProject.tracks = [
            Track(id: "t_ios", type: .iosScreen, file: "media/ios_screen.wav", startOffsetUs: 0),
            Track(id: "t_mic", type: .microphone, file: "media/mic.wav", startOffsetUs: 0)
        ]
        let cutTimeline = Timeline(segments: [
            Segment(id: "seg_cut", sourceStartUs: 0, sourceEndUs: 2_000_000, status: .cut),
            Segment(id: "seg_keep", sourceStartUs: 2_000_000, sourceEndUs: iosProject.sourceDurationUs, status: .keep, layout: .iosShowcase)
        ])
        let iosModel = EditorModel(project: iosProject, timeline: cutTimeline, transcript: Fixtures.editorTranscript())
        iosModel.restore(segmentID: "seg_cut")
        #expect(iosModel.timeline.segments[0].status == .keep)
        #expect(iosModel.timeline.segments[0].layout == .iosShowcase)
    }

    // MARK: - ExportModel & ProjectListModel

    @Test("ExportModel 防重复启动、进度钳制、取消/重试/完成与 ProjectListModel 安全删除")
    func exportModelAndProjectListLogic() {
        let exp = ExportModel(timelineDurationUs: 10_000_000)
        var startCount = 0
        var cancelCount = 0
        var revealedURL: URL?
        exp.onStartExport = { _ in startCount += 1 }
        exp.onCancelExport = { cancelCount += 1 }
        exp.onRevealOutput = { revealedURL = $0 }

        for spec in ExportModel.Spec.allCases {
            exp.spec = spec
            #expect(exp.estimatedBytes > 0)
        }

        exp.start()
        exp.start() // 运行中再次 start 应被忽略
        #expect(startCount == 1)
        #expect(exp.isRunning)

        exp.updateProgress(doneUs: 5_000_000, remainingUs: 3_000_000)
        #expect(abs(exp.progress - 0.5) < 1e-6)

        exp.cancel()
        #expect(cancelCount == 1)
        #expect(exp.phase == .idle)

        exp.start()
        exp.markFailed(reason: "磁盘满")
        #expect(exp.phase == .failed("磁盘满"))
        exp.retry()
        #expect(startCount == 3)

        let outURL = URL(fileURLWithPath: "/tmp/demo.mp4")
        exp.markFinished(outputURL: outURL)
        #expect(exp.progress == 1.0)
        exp.revealOutput()
        #expect(revealedURL == outURL)

        // ProjectListModel: 磁盘删除失败时条目保留，成功时移除
        let list = Fixtures.projectList()
        let initialCount = list.projects.count
        list.onDeleteProject = { _ in false }
        list.remove("p1")
        #expect(list.projects.count == initialCount)

        list.onDeleteProject = { _ in true }
        list.remove("p1")
        #expect(list.projects.count == initialCount - 1)

        #expect(ExportModel.Spec.srt.fileExtension == "srt")
        exp.spec = .srt
        #expect(exp.estimatedBytes > 0)
        #expect(!exp.supportsAudioLoudness)
    }

    @Test("EditorModel 一键去口头禅保护操作重叠词并支持撤销")
    func editorModelFillerCut() {
        let project = Project(
            createdAt: "2026-12-24T00:00:00Z",
            state: .ready,
            canvas: Canvas(width: 1920, height: 1080, fps: 60),
            style: Style(
                wallpaper: "gradient_midnight",
                paddingPx: 48,
                cornerRadiusPx: 16,
                portraitMode: "off",
                iosBezelEnabled: false
            ),
            tracks: [],
            sourceDurationUs: 5_000_000
        )
        let transcript = Transcript(
            language: "zh",
            model: "test",
            words: [
                Word(text: "你好", startUs: 200_000, endUs: 500_000, confidence: 0.95),
                Word(text: "嗯", startUs: 600_000, endUs: 850_000, confidence: 0.90),
                Word(text: "FocusCut", startUs: 1_000_000, endUs: 1_600_000, confidence: 0.95)
            ]
        )
        let timeline = Timeline(segments: [
            Segment(id: "seg_0001", sourceStartUs: 0, sourceEndUs: 5_000_000, status: .keep, layout: .macWithPip)
        ])
        let model = EditorModel(project: project, timeline: timeline, transcript: transcript, mouseEvents: [])
        let originalDuration = model.timelineDurationUs
        model.applyFillerCutInMemory()
        #expect(model.timelineDurationUs < originalDuration)
        #expect(model.canUndo)
    }
}
