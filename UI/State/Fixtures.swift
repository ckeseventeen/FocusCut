import Foundation

/// 界面骨架用的假数据。
///
/// 全部取自 `SampleSpec`（T-04 的合成样本规格）或在它基础上扩展，保证骨架看到的数据
/// 与命令行生成的合成样本是同一套结构。**不是真实录制数据**。
///
/// 标 `@MainActor`：构造的都是 `@MainActor` 的状态模型。
@MainActor
enum Fixtures {

    // MARK: - 剪辑台

    /// 文稿：比 `SampleSpec.transcript` 更密，覆盖三个段（含被剪掉的 seg_0002），
    /// 这样文稿区能同时显示正常文字和删除线。
    static func editorTranscript() -> Transcript {
        Transcript(
            language: "zh",
            model: "openai_whisper-large-v3",
            words: [
                // seg_0001（keep，0 – 3.25s）
                Word(text: "今天", startUs: 200_000, endUs: 500_000, confidence: 0.94),
                Word(text: "演示", startUs: 500_000, endUs: 900_000, confidence: 0.91),
                Word(text: "这个", startUs: 1_200_000, endUs: 1_500_000, confidence: 0.89),
                Word(text: "功能", startUs: 1_500_000, endUs: 1_900_000, confidence: 0.93),
                Word(text: "负载", startUs: 2_100_000, endUs: 2_500_000, confidence: 0.90),
                Word(text: "均衡", startUs: 2_500_000, endUs: 2_900_000, confidence: 0.92),
                // seg_0002（cut，3.25 – 8.3s）
                Word(text: "嗯", startUs: 3_600_000, endUs: 3_950_000, confidence: 0.62),
                Word(text: "那个", startUs: 3_950_000, endUs: 4_300_000, confidence: 0.71),
                Word(text: "就是", startUs: 4_600_000, endUs: 5_000_000, confidence: 0.68),
                Word(text: "那个", startUs: 5_000_000, endUs: 5_400_000, confidence: 0.74),
                Word(text: "我们", startUs: 5_800_000, endUs: 6_200_000, confidence: 0.88),
                Word(text: "先", startUs: 6_200_000, endUs: 6_600_000, confidence: 0.85),
                Word(text: "说一下", startUs: 6_600_000, endUs: 7_000_000, confidence: 0.90),
                Word(text: "那个", startUs: 7_300_000, endUs: 7_700_000, confidence: 0.66),
                // seg_0003（keep，8.3 – 20s）
                Word(text: "然后", startUs: 9_000_000, endUs: 9_300_000, confidence: 0.87),
                Word(text: "点击", startUs: 12_100_000, endUs: 12_400_000, confidence: 0.92),
                Word(text: "这里", startUs: 12_400_000, endUs: 12_800_000, confidence: 0.90),
                Word(text: "就能", startUs: 14_000_000, endUs: 14_400_000, confidence: 0.91),
                Word(text: "看到", startUs: 14_400_000, endUs: 14_800_000, confidence: 0.93),
                Word(text: "结果", startUs: 14_800_000, endUs: 15_200_000, confidence: 0.89),
                Word(text: "最后", startUs: 16_500_000, endUs: 16_900_000, confidence: 0.90),
                Word(text: "导出", startUs: 16_900_000, endUs: 17_300_000, confidence: 0.94),
                Word(text: "成片", startUs: 17_300_000, endUs: 17_700_000, confidence: 0.92)
            ],
            silences: SampleSpec.silences.map { Silence(startUs: $0.startUs, endUs: $0.endUs) }
        )
    }

    static func editor(loadState: EditorModel.LoadState = .ready) -> EditorModel {
        EditorModel(
            project: SampleSpec.project,
            timeline: SampleSpec.timeline,
            transcript: editorTranscript(),
            loadState: loadState
        )
    }

    /// 触发一次会被校验器拒绝的编辑：强行提交将含缩放的 seg_0001 标记为 cut 的非法 EDL。
    ///
    /// 用来截「EDL 校验失败」状态——错误来自真实校验器，不是手写的文案。
    static func editorWithRejectedEdit() -> EditorModel {
        let model = editor()
        var invalid = model.timeline
        if !invalid.segments.isEmpty {
            invalid.segments[0].status = .cut
            invalid.segments[0].layout = nil
        }
        model.commit(invalid, style: nil)
        return model
    }

    // MARK: - 录制器

    static func recorderSources(allSelected: Bool) -> [RecorderModel.Source] {
        [
            RecorderModel.Source(
                id: "src_mac", kind: .macScreen, device: "内置显示器",
                isSelected: allSelected, availability: .available
            ),
            RecorderModel.Source(
                id: "src_ios", kind: .iosScreen, device: "iPad Pro（USB）",
                isSelected: allSelected, availability: .available
            ),
            RecorderModel.Source(
                id: "src_cam", kind: .camera, device: "iPhone 16 Pro（连续互通）",
                isSelected: allSelected, availability: .available
            ),
            RecorderModel.Source(
                id: "src_mic", kind: .microphone, device: "Shure MV7",
                isSelected: allSelected, availability: .available
            ),
            RecorderModel.Source(
                id: "src_mic_bt", kind: .microphone, device: "AirPods Pro",
                isSelected: false, availability: .occupied("Zoom")
            )
        ]
    }

    static func permissions(denied: Set<PermissionKind> = []) -> PermissionStore {
        var statuses: [PermissionKind: PermissionStatus] = [:]
        for kind in PermissionKind.allCases {
            statuses[kind] = denied.contains(kind) ? .denied : .granted
        }
        return PermissionStore(statuses: statuses)
    }

    static func recorder(
        allSelected: Bool = true,
        denied: Set<PermissionKind> = [],
        availableDiskBytes: Int64 = SkeletonPlaceholders.availableDiskBytes
    ) -> RecorderModel {
        RecorderModel(
            sources: recorderSources(allSelected: allSelected),
            permissions: permissions(denied: denied),
            availableDiskBytes: availableDiskBytes
        )
    }

    /// 录制中：已录时长取占位值。
    static func recorderRecording() -> RecorderModel {
        let model = recorder()
        model.start()
        model.updateRecordedDuration(SkeletonPlaceholders.recordingDurationUs)
        return model
    }

    /// 预检被权限拦下。
    static func recorderBlockedByPermission() -> RecorderModel {
        let model = recorder(denied: [.microphone])
        model.start()
        return model
    }

    /// 预检被磁盘空间拦下。
    static func recorderBlockedByDisk() -> RecorderModel {
        let model = recorder(availableDiskBytes: SkeletonPlaceholders.insufficientDiskBytes)
        model.start()
        return model
    }

    // MARK: - 导出

    static func export() -> ExportModel {
        ExportModel(timelineDurationUs: SampleSpec.timeline.timelineDurationUs)
    }

    static func exportRunning() -> ExportModel {
        let model = export()
        model.start()
        model.updateProgress(doneUs: 7_400_000, remainingUs: 7_500_000)
        return model
    }

    static func exportFailed() -> ExportModel {
        let model = export()
        model.start()
        model.markFailed(reason: "磁盘空间不足，写入中断。已导出的部分已保留。")
        return model
    }

    // MARK: - 工程列表

    static func projectList() -> ProjectListModel {
        ProjectListModel(projects: [
            ProjectSummary(
                id: "p1", name: "负载均衡原理讲解", createdAt: "2026-12-11T10:00:00Z",
                durationUs: 20_000_000, trackCount: 4, state: .ready
            ),
            ProjectSummary(
                id: "p2", name: "FocusCut 界面演示", createdAt: "2026-12-09T15:30:00Z",
                durationUs: 185_000_000, trackCount: 3, state: .ready
            ),
            ProjectSummary(
                id: "p3", name: "未完成的录制", createdAt: "2026-12-08T09:12:00Z",
                durationUs: 42_000_000, trackCount: 2, state: .recording
            )
        ])
    }

    static func emptyProjectList() -> ProjectListModel {
        ProjectListModel(projects: [])
    }
}
