import Foundation

/// 合成样本的已知答案（V3）。
///
/// `measure-sync` / `measure-cuts` 测出来的数必须和这里对上，对不上就说明工具或算法有问题。
/// 这份文件只存在于合成样本里，真实工程包没有。
public struct SampleExpectation: Codable, Equatable, Sendable {

    /// 源素材总时长（微秒）。
    public var sourceDurationUs: Int64

    /// 轨道数量。
    public var trackCount: Int

    /// 各轨的声明偏移（微秒），键是轨道 id。
    public var startOffsetsUs: [String: Int64]

    /// 已知静音段（源时间，微秒）。
    public var silencesUs: [Silence]

    /// 已知切点（源时间，微秒）。
    public var cutPointsUs: [Int64]

    /// 合成音频的采样率。
    public var sampleRate: Int

    /// 合成音频的位深。
    public var bitsPerSample: Int

    public init(
        sourceDurationUs: Int64,
        trackCount: Int,
        startOffsetsUs: [String: Int64],
        silencesUs: [Silence],
        cutPointsUs: [Int64],
        sampleRate: Int,
        bitsPerSample: Int
    ) {
        self.sourceDurationUs = sourceDurationUs
        self.trackCount = trackCount
        self.startOffsetsUs = startOffsetsUs
        self.silencesUs = silencesUs
        self.cutPointsUs = cutPointsUs
        self.sampleRate = sampleRate
        self.bitsPerSample = bitsPerSample
    }

    /// 期望的 EDL（与 `data/timeline.json` 一致）。
    public var timeline: Timeline {
        SampleSpec.timeline
    }

    /// 期望的工程元信息（与 `project.json` 一致）。
    public var project: Project {
        SampleSpec.project
    }
}

/// 合成样本的固定规格。
///
/// 全部取自 spec.md §6.2 / §6.3 的示例，保证样本本身就是一个合法的工程包。
public enum SampleSpec {

    /// 源素材总时长：20 秒。
    public static let sourceDurationUs: Int64 = 20_000_000

    /// 采样率。
    public static let sampleRate = 48_000

    /// 位深。
    public static let bitsPerSample = 24

    /// 已知静音段。
    public static let silences: [TimeRange] = [
        TimeRange(startUs: 3_000_000, endUs: 3_500_000),
        TimeRange(startUs: 8_000_000, endUs: 8_600_000)
    ]

    /// 已知切点：都落在静音段内部。
    public static let cutPointsUs: [Int64] = [3_250_000, 8_300_000]

    /// 四条轨道的声明偏移（微秒）。
    public static let startOffsetsUs: [String: Int64] = [
        "t_mac": 0,
        "t_ios": 42_000,
        "t_cam": 18_000,
        "t_mic": 0
    ]

    /// 工程元信息。
    public static var project: Project {
        Project(
            schemaVersion: AppConstants.schemaVersion,
            createdAt: "2026-12-11T10:00:00Z",
            state: .ready,
            canvas: Canvas(width: 3840, height: 2160, fps: AppConstants.defaultFrameRate),
            style: Style(
                wallpaper: "gradient_midnight",
                paddingPx: 64,
                cornerRadiusPx: 20,
                portraitMode: "blur_background",
                iosBezelEnabled: true
            ),
            tracks: tracks,
            sourceDurationUs: sourceDurationUs
        )
    }

    /// 四条轨道。
    public static var tracks: [Track] {
        [
            Track(id: "t_mac", type: .macScreen, file: "media/mac_screen.wav", startOffsetUs: 0),
            Track(
                id: "t_ios", type: .iosScreen, device: "iPad Pro",
                file: "media/ios_screen.wav", startOffsetUs: 42_000
            ),
            Track(
                id: "t_cam", type: .camera, device: "iPhone 16 Pro (Continuity)",
                file: "media/camera.wav", startOffsetUs: 18_000
            ),
            Track(
                id: "t_mic", type: .microphone, device: "Shure MV7",
                file: "media/mic.wav", startOffsetUs: 0
            )
        ]
    }

    /// 剪辑决策表：三段首尾相接，切点落在静音段内。
    public static var timeline: Timeline {
        Timeline(
            schemaVersion: AppConstants.schemaVersion,
            segments: [
                Segment(
                    id: "seg_0001",
                    sourceStartUs: 0,
                    sourceEndUs: 3_250_000,
                    status: .keep,
                    reason: "开场讲解",
                    layout: .macWithPip,
                    audioFadeUs: AppConstants.audioCrossfadeUs
                ),
                Segment(
                    id: "seg_0002",
                    sourceStartUs: 3_250_000,
                    sourceEndUs: 8_300_000,
                    status: .cut,
                    reason: "口误重说 + 静音气口"
                ),
                Segment(
                    id: "seg_0003",
                    sourceStartUs: 8_300_000,
                    sourceEndUs: sourceDurationUs,
                    status: .keep,
                    reason: "核心演示",
                    layout: .iosShowcase,
                    audioFadeUs: AppConstants.audioCrossfadeUs
                )
            ],
            zooms: [
                Zoom(
                    id: "zoom_0001",
                    sourceStartUs: 1_000_000,
                    sourceEndUs: 2_400_000,
                    targetPoint: TargetPoint(x: 0.65, y: 0.32),
                    scale: 1.8,
                    easing: .spring
                ),
                Zoom(
                    id: "zoom_0002",
                    sourceStartUs: 12_000_000,
                    sourceEndUs: 13_500_000,
                    targetPoint: TargetPoint(x: 0.4, y: 0.6),
                    scale: 2.0,
                    easing: .spring
                )
            ]
        )
    }

    /// 字级文稿，与静音段对齐。
    public static var transcript: Transcript {
        Transcript(
            schemaVersion: AppConstants.schemaVersion,
            language: "zh",
            model: "openai_whisper-large-v3",
            words: [
                Word(text: "今天", startUs: 200_000, endUs: 500_000, confidence: 0.94),
                Word(text: "演示", startUs: 500_000, endUs: 900_000, confidence: 0.91),
                Word(text: "这个", startUs: 1_200_000, endUs: 1_500_000, confidence: 0.89),
                Word(text: "功能", startUs: 1_500_000, endUs: 1_900_000, confidence: 0.93),
                Word(text: "然后", startUs: 9_000_000, endUs: 9_300_000, confidence: 0.87),
                Word(text: "点击", startUs: 12_100_000, endUs: 12_400_000, confidence: 0.92),
                Word(text: "这里", startUs: 12_400_000, endUs: 12_800_000, confidence: 0.90)
            ],
            silences: silences.map { Silence(startUs: $0.startUs, endUs: $0.endUs) }
        )
    }

    /// 鼠标事件，两个点击簇分别对应两个缩放区间。
    public static var mouseEvents: [MouseEvent] {
        [
            MouseEvent(tUs: 1_000_000, type: .move, x: 0.60, y: 0.35),
            MouseEvent(tUs: 1_200_000, type: .leftDown, x: 0.65, y: 0.32),
            MouseEvent(tUs: 1_250_000, type: .leftUp, x: 0.65, y: 0.32),
            MouseEvent(tUs: 1_800_000, type: .move, x: 0.63, y: 0.33),
            MouseEvent(tUs: 12_000_000, type: .move, x: 0.38, y: 0.58),
            MouseEvent(tUs: 12_100_000, type: .leftDown, x: 0.40, y: 0.60),
            MouseEvent(tUs: 12_150_000, type: .leftUp, x: 0.40, y: 0.60),
            MouseEvent(tUs: 12_600_000, type: .scroll, x: 0.40, y: 0.60, deltaY: -3)
        ]
    }

    /// 已知答案。
    public static var expectation: SampleExpectation {
        SampleExpectation(
            sourceDurationUs: sourceDurationUs,
            trackCount: tracks.count,
            startOffsetsUs: startOffsetsUs,
            silencesUs: silences.map { Silence(startUs: $0.startUs, endUs: $0.endUs) },
            cutPointsUs: cutPointsUs,
            sampleRate: sampleRate,
            bitsPerSample: bitsPerSample
        )
    }
}

/// 合成样本生成器（V3）。
public enum SampleGenerator {

    /// 在指定目录生成一个已知正确答案的合成工程包。
    ///
    /// - Parameter root: 目标目录。已存在时会被覆盖。
    /// - Returns: 写入的已知答案。
    @discardableResult
    public static func generate(at root: URL) throws -> SampleExpectation {
        let package = ProjectPackage(root: root)
        let manager = FileManager.default

        // 已存在就整个清掉，避免残留旧文件混进新样本。
        if manager.fileExists(atPath: root.path) {
            try manager.removeItem(at: root)
        }
        for directory in [package.mediaDirectory, package.dataDirectory, package.historyDirectory, package.derivedDirectory] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        try package.writeJSON(SampleSpec.project, to: package.projectJSON)
        try package.writeJSON(SampleSpec.timeline, to: package.timelineJSON)
        try package.writeJSON(SampleSpec.transcript, to: package.transcriptJSON)
        try package.writeAtomically(
            Data(try MouseEventJSONL.encode(SampleSpec.mouseEvents).utf8),
            to: package.mouseEventsJSONL
        )
        try package.writeJSON(SampleSpec.expectation, to: package.expectedJSON)

        // 每条轨道生成一段合成音频，开头按声明偏移填充静音。
        for track in SampleSpec.tracks {
            let spec = SyntheticAudioSpec(
                sampleRate: SampleSpec.sampleRate,
                bitsPerSample: SampleSpec.bitsPerSample,
                durationUs: SampleSpec.sourceDurationUs,
                startOffsetUs: track.startOffsetUs,
                silences: SampleSpec.silences
            )
            let wave = SyntheticAudio.render(spec)
            try package.writeAtomically(wave.encoded(), to: package.trackURL(track))
        }

        return SampleSpec.expectation
    }
}
