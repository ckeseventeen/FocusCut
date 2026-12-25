import Foundation

/// 全项目唯一的常量声明处。
///
/// 业务代码和测试都从这里取值，禁止在别处出现字面量。
/// 对应 spec.md §7.5。
///
/// 时间相关的常量一律是 `Int64` 微秒（D2），禁止用 `TimeInterval` 表示时间点或时长。
public enum AppConstants {

    // MARK: - 采集

    /// 默认采集帧率（fps）。
    public static let defaultFrameRate: Int = 60

    /// 视频分片写入的片段间隔：2 秒一个片段（D6 崩溃恢复）。
    public static let movieFragmentIntervalUs: Int64 = 2_000_000

    // MARK: - 音频

    /// 默认音频采样率（Hz，48kHz 24-bit PCM，spec.md §6.1）。
    public static let defaultAudioSampleRate: Int = 48_000

    /// 切点两侧强制交叉淡化的时长：20 毫秒（D7）。
    public static let audioCrossfadeUs: Int64 = 20_000

    /// RMS 能量包络的滑窗时长：10 毫秒（T-03）。
    public static let silenceFrameWindowUs: Int64 = 10_000

    /// RMS 能量包络的步进间隔：5 毫秒，保证静音边界误差 ≤ 5ms（T-03）。
    public static let silenceFrameHopUs: Int64 = 5_000

    /// 识别为有效静音的最短时长：140 毫秒（T-03）。
    public static let silenceMinDurationUs: Int64 = 140_000

    /// 静音瞬态毛刺合并上限：20 毫秒内短脉冲视作同一静音段。
    public static let silenceGlitchMergeUs: Int64 = 20_000

    /// 判定静音的 RMS 阈值（dBFS）。
    public static let silenceThresholdDbfs: Double = -38.0

    /// 静音检测最小动态范围（dB）：低于此值说明高底噪平直，拒绝误检静音。
    public static let silenceMinDynamicRangeDb: Double = 10.0

    /// 候选切点向静音段吸附的最大搜索半径：20 毫秒（T-03）。
    public static let silenceSnapSearchRadiusUs: Int64 = 20_000

    /// 无 LLM 一键去静音时的最短删减空白：900 毫秒。
    public static let autoCutMinSilenceUs: Int64 = 900_000

    /// 气口（切点前后保留的静音）取值下限：120 毫秒。
    public static let breathMinUs: Int64 = 120_000

    /// 气口取值上限：200 毫秒。
    ///
    /// 上限的来源：实测人声自然停顿多在 150–250 毫秒，超过 200 毫秒的空白在粗剪里
    /// 听起来像卡顿，应该由剪辑决策删掉而不是靠气口保留。
    public static let breathMaxUs: Int64 = 200_000

    /// 气口的默认取值：160 毫秒。
    public static let breathDefaultUs: Int64 = 160_000

    // MARK: - 自动缩放

    /// 缩放倍数下限（1.0 = 不放大）。
    public static let zoomMinScale: Double = 1.0

    /// 缩放倍数上限。
    public static let zoomMaxScale: Double = 3.0

    /// 默认缩放倍数：点击处放大到 1.6 倍。
    public static let zoomDefaultScale: Double = 1.6

    /// 剪辑台手动调节缩放时允许的最小倍数（再小就等于不缩放，应直接删除该缩放）。
    public static let zoomManualMinScale: Double = 1.1

    /// 剪辑台「缩小 / 放大」按钮每次调整的倍数步长。
    public static let zoomScaleStep: Double = 0.2

    /// 剪辑台缩放快捷预设倍数。
    public static let zoomScalePresets: [Double] = [1.2, 1.4, 1.6, 2.0, 2.4]

    /// 缩放推入 / 推出的过渡时长：450 毫秒。
    public static let zoomTransitionUs: Int64 = 450_000

    /// 鼠标事件空间聚类半径（归一化屏幕坐标，0–1）：0.06 约等于 1080p 屏上 115 像素。
    public static let zoomClusterRadius: Double = 0.06

    /// 鼠标事件聚类的时间窗：600 毫秒内的相邻事件视为同一次操作。
    public static let zoomClusterWindowUs: Int64 = 600_000

    /// 两次缩放区间之间的最小间隔：小于此值就合并，避免画面抖动。
    public static let zoomMinGapUs: Int64 = 800_000

    /// 点击结束后保持放大的延后时长：600 毫秒。
    public static let zoomHoldPaddingUs: Int64 = 600_000

    /// 快捷键手动打点缩放的默认总时长：2.4 秒。
    public static let zoomBookmarkDurationUs: Int64 = 2_400_000

    /// 弹簧动画固有角频率。
    public static let springNaturalFrequency: Double = 10.0

    /// 弹簧阻尼比：1.0（临界阻尼），保证单调递增且 0% 过冲（满足 ≤ 2%）。
    public static let springDampingRatio: Double = 1.0

    /// 光标平滑的最大允许偏离（归一化画布宽度）：1%。
    public static let cursorMaxDeviation: Double = 0.01

    /// 光标点击波纹持续时长：350 毫秒。
    public static let cursorClickRippleDurationUs: Int64 = 350_000

    /// 键盘快捷键角标悬浮显示时长：1.4 秒。
    public static let keystrokeDisplayDurationUs: Int64 = 1_400_000

    // MARK: - 磁盘预检与导出

    /// 录制前磁盘预检默认估算时长（默认 10 分钟，可按需调整或软放行）。
    public static let defaultPreflightDurationMinutes: Int = 10

    /// 放行软预警时仍需保证的最低磁盘安全余量（500 MB）。
    public static let minimumRecordingDiskBytes: Int64 = 500_000_000

    /// 画中画人像比例下限 / 默认 / 上限（相对输出画布高度）。
    public static let portraitMinScale: Double = 0.15
    public static let portraitDefaultScale: Double = 0.28
    public static let portraitMaxScale: Double = 0.60

    /// 各采集轨估算写入速率（字节 / 分钟）。
    public static let macScreenBytesPerMinute: Int64 = 900_000_000
    public static let iosScreenBytesPerMinute: Int64 = 600_000_000
    public static let cameraBytesPerMinute: Int64 = 400_000_000
    public static let microphoneBytesPerMinute: Int64 = 30_000_000

    /// 导出格式估算码率（字节 / 分钟）。
    public static let export1080pBytesPerMinute: Int64 = 180_000_000
    public static let export4kBytesPerMinute: Int64 = 480_000_000
    public static let exportGifBytesPerMinute: Int64 = 45_000_000

    /// GIF 导出默认帧率。
    public static let gifDefaultFps: Int = 15

    // MARK: - AI 与密钥

    /// 单次会话云端 LLM 最大调用次数上限（D11）。
    public static let llmMaxCallsPerSession: Int = 20

    /// 云端 LLM 校验失败后的最大重试次数。
    public static let llmMaxRetries: Int = 2

    /// 系统钥匙串服务名（D11）。
    public static let llmKeychainService: String = "local.focuscut.llm"

    /// 默认云端 LLM 接口地址与模型名（用户可在原生设置窗口覆盖）。
    public static let defaultLLMEndpoint: String = "https://api.openai.com/v1/chat/completions"
    public static let defaultLLMModel: String = "gpt-4o-mini"
    public static let llmEndpointDefaultsKey: String = "focuscut.llm.endpoint"
    public static let llmModelDefaultsKey: String = "focuscut.llm.model"
    public static let transcriptionLanguageDefaultsKey: String = "focuscut.transcription.language"
    public static let whisperBinaryPathDefaultsKey: String = "focuscut.whisper.bin"
    public static let whisperModelPathDefaultsKey: String = "focuscut.whisper.model"
    public static let workspaceDirectoryDefaultsKey: String = "focuscut.workspace.directory"
    public static let lastExportDirectoryDefaultsKey: String = "focuscut.export.lastDirectory"
    public static let obsidianScriptsDirectoryDefaultsKey: String = "focuscut.teleprompter.scriptsDirectory"
    public static let defaultObsidianScriptsRelativePath: String = "ts-brain/03-Career/副业发展"
    public static let contentFactoryRecordingSubdir: String = "02-录制-FocusCut"
    public static let contentFactoryExportSubdir: String = "04-导出"

    // MARK: - 外部素材导入

    /// 导入纯图片作为画面素材时的默认时长：10 秒。
    public static let defaultImportedImageDurationUs: Int64 = 10_000_000

    // MARK: - 撤销与快照

    /// `timeline.history/` 里保留的快照数量上限，超出后丢弃最旧的（D5）。
    public static let snapshotRetentionCount: Int = 50

    // MARK: - 隐身提词器与脚本对齐

    /// 提词器匀速兜底模式默认语速（字或词 / 分钟）。
    public static let prompterDefaultWPM: Int = 180

    /// 提词器连续未命中锚点后进入「自由发挥悬停」的等待阈值：2.5 秒。
    public static let prompterHoldThresholdUs: Int64 = 2_500_000

    /// 自由发挥悬停期间向后监听回接的句子滑动窗口大小。
    public static let prompterReentryWindowSentences: Int = 3

    /// 单句语音跟随推进所需的最低锚点权重命中比例。
    public static let prompterMinAnchorMatchRatio: Double = 0.45

    /// 提词器顶置浮窗默认宽度与高度（pt）。
    public static let prompterHUDDefaultWidth: Double = 580
    public static let prompterHUDDefaultHeight: Double = 220

    /// 提词器浮窗尺寸边界（pt）。
    public static let prompterHUDMinWidth: Double = 420
    public static let prompterHUDMaxWidth: Double = 960
    public static let prompterHUDMinHeight: Double = 140
    public static let prompterHUDMaxHeight: Double = 520

    /// 提词器浮窗正文字号默认与边界（pt）。
    public static let prompterDefaultFontSize: Double = 16
    public static let prompterMinFontSize: Double = 13
    public static let prompterMaxFontSize: Double = 26

    /// 无句末标点的超长句按逗号软拆分的字数阈值。
    public static let prompterSoftClauseMaxChars: Int = 56

    // MARK: - 音频响度归一化与智能避让

    /// 导出成片的目标响度（LUFS 近似值）。
    public static let audioTargetLufs: Double = -14.0

    /// 导出成片的真峰值安全上限（dBFS），防止削波失真。
    public static let audioTruePeakLimitDbfs: Double = -1.0

    /// 智能避让人像画中画时的额外安全边距（归一化画布比例）。
    public static let zoomPortraitAvoidPadding: Double = 0.04

    // MARK: - 光标淡出、人像避让与无操作空档

    /// 光标静止多久后开始平滑淡出（2.5 秒）。
    public static let cursorIdleFadeDelayUs: Int64 = 2_500_000

    /// 光标淡出过渡时长（400 毫秒）。
    public static let cursorIdleFadeDurationUs: Int64 = 400_000

    /// 镜头推近时人像画中画的自动缩小倍率。
    public static let portraitZoomShrinkScale: Double = 0.72

    /// 判定无操作空档的最短持续时长（1.5 秒）。
    public static let idleGapMinDurationUs: Int64 = 1_500_000

    /// 裁剪无操作空档时两端保留的缓冲时长（400 毫秒）。
    public static let idleGapKeepPaddingUs: Int64 = 400_000

    /// 点击/按键活动保护缓冲半径（500 毫秒）。
    public static let idleActivityPaddingUs: Int64 = 500_000

    /// 缩放节奏防抽搐的最短有效时长（900 毫秒 = 2×过渡时长；低于单次点击默认缩放时长 450+600=1050 毫秒，避免误删单点缩放）。
    public static let zoomMinEffectiveDurationUs: Int64 = 900_000

    /// 体检推荐的常规缩放倍率上限。
    public static let zoomAuditMaxRecommendedScale: Double = 2.2

    // MARK: - 字幕、口头禅、章节与 Agent 提案护栏

    /// 字幕按停顿断句的阈值（350 毫秒）。
    public static let subtitlePauseBreakUs: Int64 = 350_000

    /// 单条中文字幕建议字符上限。
    public static let subtitleMaxCJKCharsPerCue: Int = 18

    /// 单条英文/拉丁字幕建议字符上限。
    public static let subtitleMaxLatinCharsPerCue: Int = 42

    /// 单条字幕最长停留时间（5 秒）。
    public static let subtitleMaxCueDurationUs: Int64 = 5_000_000

    /// 无脚本时按长停顿自动划分章节的最短停顿阈值（3 秒）。
    public static let chapterDefaultGapUs: Int64 = 3_000_000

    /// Agent 提案中单条删减超过该时长（30 秒）时默认标为需人工复核。
    public static let proposalMaxAutoCutUs: Int64 = 30_000_000

    /// 相邻口吃重复词检测的最大间隔（600 毫秒）。
    public static let stutterRepeatMaxGapUs: Int64 = 600_000

    // MARK: - 工程包

    /// 当前工程包格式版本（D1）。
    public static let schemaVersion: Int = 1
}
