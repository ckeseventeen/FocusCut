import Foundation

/// `project.json` 的模型（spec.md §6.2）。
///
/// 时间字段一律 `Int64` 微秒、字段名以 `Us` 结尾（D2）。
public struct Project: Codable, Equatable, Sendable {

    public var schemaVersion: Int
    /// ISO 8601 UTC 字符串，例如 `2026-12-11T10:00:00Z`。
    ///
    /// 刻意用 `String` 而不是 `Date`：`Date` 的默认 Codable 策略会编码成数字，
    /// 与 spec 里的字符串格式不一致，往返后 JSON 形状会变。
    public var createdAt: String
    public var state: ProjectState
    public var canvas: Canvas
    public var style: Style
    public var tracks: [Track]
    /// 源素材总时长（微秒）。
    public var sourceDurationUs: Int64

    public init(
        schemaVersion: Int = AppConstants.schemaVersion,
        createdAt: String,
        state: ProjectState,
        canvas: Canvas,
        style: Style,
        tracks: [Track],
        sourceDurationUs: Int64
    ) {
        self.schemaVersion = schemaVersion
        self.createdAt = createdAt
        self.state = state
        self.canvas = canvas
        self.style = style
        self.tracks = tracks
        self.sourceDurationUs = sourceDurationUs
    }
}

/// 工程状态机（D6）：`recording` → `finalizing` → `ready`。
///
/// 录制中断时停在 `recording`，由恢复流程补齐后推进。
public enum ProjectState: String, Codable, Equatable, Sendable, CaseIterable {
    case recording
    case finalizing
    case ready
}

/// 输出画布。
public struct Canvas: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var fps: Int

    public init(width: Int, height: Int, fps: Int) {
        self.width = width
        self.height = height
        self.fps = fps
    }

    /// 用画布帧率构造帧钟。
    public var clock: FrameClock {
        FrameClock(fps: fps)
    }
}

/// 全局样式。
public struct Style: Codable, Equatable, Sendable {
    public var wallpaper: String
    public var paddingPx: Int
    public var cornerRadiusPx: Int
    public var portraitMode: String
    public var iosBezelEnabled: Bool
    /// 是否独立渲染平滑光标（缺省向后兼容默认为 true）。
    public var cursorEnabled: Bool
    /// 是否在点击处渲染波纹动效（缺省向后兼容默认为 true）。
    public var clickEffectEnabled: Bool
    /// 是否在画布上叠加键盘快捷键角标（缺省向后兼容默认为 false）。
    public var keystrokeOverlayEnabled: Bool
    /// 人像画中画位置（`top_left` / `top_right` / `center_left` / `center_right` / `bottom_left` / `bottom_right`，缺省右下）。
    public var portraitCorner: String
    /// 人像画中画相对画布高度比例（0.15–0.60，缺省 0.28）。
    public var portraitScale: Double
    /// 人像画中画外框形状（`circle` / `rounded_rect` / `rectangle`，缺省 `circle`）。
    public var portraitShape: String
    /// 是否水平镜像翻转摄像头人像（缺省 false）。
    public var portraitMirrored: Bool
    /// 麦克风音量倍乘（0.0–1.5，缺省 1.0）。
    public var micVolume: Double
    /// 系统内录 / 视频原声音量倍乘（0.0–1.5，缺省 1.0）。
    public var systemAudioVolume: Double
    /// 麦克风静音开关（缺省 false）。
    public var micMuted: Bool
    /// 系统内录 / 视频原声静音开关（缺省 false）。
    public var systemAudioMuted: Bool
    /// 是否在预览与 MP4 导出时烧录成片字幕（缺省 false）。
    public var subtitlesBurnEnabled: Bool
    /// 是否在画面顶部绘制与成片时间同步的章节进度条（缺省 false）。
    public var chapterBarEnabled: Bool
    /// 是否对摄像头人像施加轻量自然磨皮（仅平滑肤质不瘦脸，缺省 false）。
    public var portraitBeautyEnabled: Bool
    /// 人声说话时是否自动压低系统音 / BGM 配乐（缺省 false）。
    public var autoDuckBgmEnabled: Bool
    /// 光标静止超过阈值后是否平滑淡出（缺省 true）。
    public var cursorIdleFadeEnabled: Bool
    /// 镜头推近时是否自动平滑缩小人像画中画以避让画面主体（缺省 true）。
    public var portraitShrinkOnZoom: Bool

    public init(
        wallpaper: String,
        paddingPx: Int,
        cornerRadiusPx: Int,
        portraitMode: String,
        iosBezelEnabled: Bool,
        cursorEnabled: Bool = true,
        clickEffectEnabled: Bool = true,
        keystrokeOverlayEnabled: Bool = false,
        portraitCorner: String = "bottom_right",
        portraitScale: Double = AppConstants.portraitDefaultScale,
        portraitShape: String = "circle",
        portraitMirrored: Bool = false,
        micVolume: Double = 1.0,
        systemAudioVolume: Double = 1.0,
        micMuted: Bool = false,
        systemAudioMuted: Bool = false,
        subtitlesBurnEnabled: Bool = false,
        chapterBarEnabled: Bool = false,
        portraitBeautyEnabled: Bool = false,
        autoDuckBgmEnabled: Bool = false,
        cursorIdleFadeEnabled: Bool = true,
        portraitShrinkOnZoom: Bool = true
    ) {
        self.wallpaper = wallpaper
        self.paddingPx = paddingPx
        self.cornerRadiusPx = cornerRadiusPx
        self.portraitMode = portraitMode
        self.iosBezelEnabled = iosBezelEnabled
        self.cursorEnabled = cursorEnabled
        self.clickEffectEnabled = clickEffectEnabled
        self.keystrokeOverlayEnabled = keystrokeOverlayEnabled
        self.portraitCorner = portraitCorner
        self.portraitScale = portraitScale
        self.portraitShape = portraitShape
        self.portraitMirrored = portraitMirrored
        self.micVolume = micVolume
        self.systemAudioVolume = systemAudioVolume
        self.micMuted = micMuted
        self.systemAudioMuted = systemAudioMuted
        self.subtitlesBurnEnabled = subtitlesBurnEnabled
        self.chapterBarEnabled = chapterBarEnabled
        self.portraitBeautyEnabled = portraitBeautyEnabled
        self.autoDuckBgmEnabled = autoDuckBgmEnabled
        self.cursorIdleFadeEnabled = cursorIdleFadeEnabled
        self.portraitShrinkOnZoom = portraitShrinkOnZoom
    }

    private enum CodingKeys: String, CodingKey {
        case wallpaper, paddingPx, cornerRadiusPx, portraitMode, iosBezelEnabled
        case cursorEnabled, clickEffectEnabled, keystrokeOverlayEnabled
        case portraitCorner, portraitScale, portraitShape, portraitMirrored
        case micVolume, systemAudioVolume, micMuted, systemAudioMuted
        case subtitlesBurnEnabled, chapterBarEnabled, portraitBeautyEnabled, autoDuckBgmEnabled, cursorIdleFadeEnabled, portraitShrinkOnZoom
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        wallpaper = try container.decode(String.self, forKey: .wallpaper)
        paddingPx = try container.decode(Int.self, forKey: .paddingPx)
        cornerRadiusPx = try container.decode(Int.self, forKey: .cornerRadiusPx)
        portraitMode = try container.decode(String.self, forKey: .portraitMode)
        iosBezelEnabled = try container.decode(Bool.self, forKey: .iosBezelEnabled)
        cursorEnabled = try container.decodeIfPresent(Bool.self, forKey: .cursorEnabled) ?? true
        clickEffectEnabled = try container.decodeIfPresent(Bool.self, forKey: .clickEffectEnabled) ?? true
        keystrokeOverlayEnabled = try container.decodeIfPresent(Bool.self, forKey: .keystrokeOverlayEnabled) ?? false
        portraitCorner = try container.decodeIfPresent(String.self, forKey: .portraitCorner) ?? "bottom_right"
        portraitScale = try container.decodeIfPresent(Double.self, forKey: .portraitScale) ?? AppConstants.portraitDefaultScale
        portraitShape = try container.decodeIfPresent(String.self, forKey: .portraitShape) ?? "circle"
        portraitMirrored = try container.decodeIfPresent(Bool.self, forKey: .portraitMirrored) ?? false
        micVolume = try container.decodeIfPresent(Double.self, forKey: .micVolume) ?? 1.0
        systemAudioVolume = try container.decodeIfPresent(Double.self, forKey: .systemAudioVolume) ?? 1.0
        micMuted = try container.decodeIfPresent(Bool.self, forKey: .micMuted) ?? false
        systemAudioMuted = try container.decodeIfPresent(Bool.self, forKey: .systemAudioMuted) ?? false
        subtitlesBurnEnabled = try container.decodeIfPresent(Bool.self, forKey: .subtitlesBurnEnabled) ?? false
        chapterBarEnabled = try container.decodeIfPresent(Bool.self, forKey: .chapterBarEnabled) ?? false
        portraitBeautyEnabled = try container.decodeIfPresent(Bool.self, forKey: .portraitBeautyEnabled) ?? false
        autoDuckBgmEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoDuckBgmEnabled) ?? false
        cursorIdleFadeEnabled = try container.decodeIfPresent(Bool.self, forKey: .cursorIdleFadeEnabled) ?? true
        portraitShrinkOnZoom = try container.decodeIfPresent(Bool.self, forKey: .portraitShrinkOnZoom) ?? true
    }
}

/// 屏幕采集范围（整屏、单窗口或自定义归一化区域）。
public enum CaptureScope: Codable, Equatable, Sendable {
    case fullDisplay(displayID: UInt32?)
    case window(windowID: UInt32, title: String)
    case region(x: Double, y: Double, width: Double, height: Double)
}

/// 采集会话配置（供 Capture 层与 UI 层跨模块共享）。
public struct CaptureConfiguration: Equatable, Sendable {
    public var scope: CaptureScope
    public var excludedWindowIDs: [UInt32]
    public var hideSystemCursor: Bool
    public var captureSystemAudio: Bool
    public var captureIOSDeviceID: String?
    public var captureCameraID: String?
    public var captureMicrophoneID: String?
    public var recordKeystrokes: Bool
    public var canvas: Canvas

    public init(
        scope: CaptureScope = .fullDisplay(displayID: nil),
        excludedWindowIDs: [UInt32] = [],
        hideSystemCursor: Bool = true,
        captureSystemAudio: Bool = true,
        captureIOSDeviceID: String? = nil,
        captureCameraID: String? = nil,
        captureMicrophoneID: String? = nil,
        recordKeystrokes: Bool = true,
        canvas: Canvas = Canvas(width: 3840, height: 2160, fps: AppConstants.defaultFrameRate)
    ) {
        self.scope = scope
        self.excludedWindowIDs = excludedWindowIDs
        self.hideSystemCursor = hideSystemCursor
        self.captureSystemAudio = captureSystemAudio
        self.captureIOSDeviceID = captureIOSDeviceID
        self.captureCameraID = captureCameraID
        self.captureMicrophoneID = captureMicrophoneID
        self.recordKeystrokes = recordKeystrokes
        self.canvas = canvas
    }
}

/// 轨道类型。
///
/// `systemAudio` 对应 spec §6.1 里的 `media/sys_audio.wav`；§6.2 的示例 tracks 没有列出它，
/// 这里按 §6.1 的文件清单补上，取值待确认（见 tasks/handoff/T-02.md）。
public enum TrackType: String, Codable, Equatable, Sendable, CaseIterable {
    case macScreen = "mac_screen"
    case iosScreen = "ios_screen"
    case camera
    case microphone
    case systemAudio = "system_audio"
}

/// 一条独立录制的轨道。
public struct Track: Codable, Equatable, Sendable {
    public var id: String
    public var type: TrackType
    /// 设备名（摄像头、麦克风、iOS 设备）。Mac 屏幕轨没有这个字段。
    public var device: String?
    /// 相对工程包根目录的路径，例如 `media/mac_screen.mov`。
    public var file: String
    /// 该轨相对主机统一时钟的起始偏移（微秒）。正值表示这条轨开始得晚。
    public var startOffsetUs: Int64

    public init(id: String, type: TrackType, device: String? = nil, file: String, startOffsetUs: Int64) {
        self.id = id
        self.type = type
        self.device = device
        self.file = file
        self.startOffsetUs = startOffsetUs
    }
}
