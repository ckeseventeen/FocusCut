import Foundation

/// AI 自动演示录屏模式。
public enum DemoExecutionMode: String, Codable, Equatable, Sendable {
    /// 操控任意 macOS 桌面应用（NSWorkspace + CGEvent + Vision OCR 定位）。
    case desktop
    /// 在极简无边框 WebKit 舞台窗口中按 CSS 选择器精准操作网页产品。
    case webStage = "web_stage"
}

/// 录制画布预设。
public enum DemoCanvasPreset: String, Codable, Equatable, Sendable {
    case hd1080 = "1080p"
    case uhd4k = "4k"

    public var canvas: Canvas {
        switch self {
        case .hd1080: return Canvas(width: 1920, height: 1080, fps: AppConstants.defaultFrameRate)
        case .uhd4k: return Canvas(width: 3840, height: 2160, fps: AppConstants.defaultFrameRate)
        }
    }
}

/// 无人录屏配音来源。
public enum DemoVoiceoverProvider: String, Codable, Equatable, Sendable {
    case none
    case macosSay = "macos_say"
    case externalCommand = "external_command"
    case audioFile = "audio_file"
}

/// 分步旁白配音配置。
public struct DemoVoiceoverConfig: Codable, Equatable, Sendable {
    public var provider: DemoVoiceoverProvider
    public var voice: String?
    public var rate: Int?
    public var language: String
    /// 外部 TTS 命令模板，支持 `{text}`、`{output}`、`{voice}`、`{language}` 占位符。
    public var commandTemplate: String?
    /// `provider == .audioFile` 时使用的本地整轨配音文件路径。
    public var audioFilePath: String?

    public init(
        provider: DemoVoiceoverProvider = .macosSay,
        voice: String? = nil,
        rate: Int? = 195,
        language: String = "zh-CN",
        commandTemplate: String? = nil,
        audioFilePath: String? = nil
    ) {
        self.provider = provider
        self.voice = voice
        self.rate = rate
        self.language = language
        self.commandTemplate = commandTemplate
        self.audioFilePath = audioFilePath
    }
}

/// 可选数字人小窗接入模式。
public enum DemoAvatarMode: String, Codable, Equatable, Sendable {
    /// 直接挂载现成数字人视频文件到 `camera` 轨。
    case videoFile = "video_file"
    /// 调用外部命令行（如 HeyGen / LivePortrait / MuseTalk 包装脚本），用 `{audio}` 生成对口型视频 `{output}` 后挂载。
    case externalCommand = "external_command"
}

/// 可选数字人小窗配置。
public struct DemoAvatarConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var mode: DemoAvatarMode
    public var videoPath: String?
    /// 外部数字人生成命令模板，支持 `{audio}`、`{output}`、`{project}` 占位符。
    public var commandTemplate: String?
    public var portraitMode: String
    public var portraitShape: String
    public var portraitCorner: String
    public var portraitScale: Double
    public var portraitMirrored: Bool

    public init(
        enabled: Bool = false,
        mode: DemoAvatarMode = .videoFile,
        videoPath: String? = nil,
        commandTemplate: String? = nil,
        portraitMode: String = "blur_background",
        portraitShape: String = "circle",
        portraitCorner: String = "bottom_right",
        portraitScale: Double = AppConstants.portraitDefaultScale,
        portraitMirrored: Bool = false
    ) {
        self.enabled = enabled
        self.mode = mode
        self.videoPath = videoPath
        self.commandTemplate = commandTemplate
        self.portraitMode = portraitMode
        self.portraitShape = portraitShape
        self.portraitCorner = portraitCorner
        self.portraitScale = portraitScale
        self.portraitMirrored = portraitMirrored
    }
}

/// 录制后全自动剪辑包装配置。
public struct DemoPostProcessConfig: Codable, Equatable, Sendable {
    public var autoZoom: Bool
    public var trimIdleGaps: Bool
    public var burnSubtitles: Bool
    public var chapterBar: Bool
    public var cursorEnabled: Bool
    public var clickEffectEnabled: Bool
    public var keystrokeOverlayEnabled: Bool
    public var portraitShrinkOnZoom: Bool

    public init(
        autoZoom: Bool = true,
        trimIdleGaps: Bool = true,
        burnSubtitles: Bool = true,
        chapterBar: Bool = true,
        cursorEnabled: Bool = true,
        clickEffectEnabled: Bool = true,
        keystrokeOverlayEnabled: Bool = true,
        portraitShrinkOnZoom: Bool = true
    ) {
        self.autoZoom = autoZoom
        self.trimIdleGaps = trimIdleGaps
        self.burnSubtitles = burnSubtitles
        self.chapterBar = chapterBar
        self.cursorEnabled = cursorEnabled
        self.clickEffectEnabled = clickEffectEnabled
        self.keystrokeOverlayEnabled = keystrokeOverlayEnabled
        self.portraitShrinkOnZoom = portraitShrinkOnZoom
    }
}

/// 动作目标定位（支持归一化坐标、实时 Vision OCR 文本或 Web CSS 选择器）。
public struct DemoTarget: Codable, Equatable, Sendable {
    public var x: Double?
    public var y: Double?
    public var ocrText: String?
    public var ocrOccurrence: Int?
    public var selector: String?

    public init(
        x: Double? = nil,
        y: Double? = nil,
        ocrText: String? = nil,
        ocrOccurrence: Int? = nil,
        selector: String? = nil
    ) {
        self.x = x
        self.y = y
        self.ocrText = ocrText
        self.ocrOccurrence = ocrOccurrence
        self.selector = selector
    }
}

/// 支持的演示操作原语。
public enum DemoActionType: String, Codable, Equatable, Sendable, CaseIterable {
    case wait
    case launchApp = "launch_app"
    case click
    case doubleClick = "double_click"
    case rightClick = "right_click"
    case move
    case typeText = "type_text"
    case hotkey
    case scroll
    case webOpen = "web_open"
    case webClick = "web_click"
    case webType = "web_type"
    case webScroll = "web_scroll"
    case shell
}

/// 单条操作与旁白步骤。
public struct DemoStep: Codable, Equatable, Sendable {
    public var id: String?
    public var chapter: String?
    public var narrate: String?
    public var action: DemoActionType
    public var appName: String?
    public var url: String?
    public var target: DemoTarget?
    public var text: String?
    public var keys: [String]?
    public var deltaY: Double?
    public var command: String?
    public var waitMs: Int64?
    public var pauseAfterMs: Int64?
    public var smoothMoveMs: Int64?
    public var zoom: Bool?

    public init(
        id: String? = nil,
        chapter: String? = nil,
        narrate: String? = nil,
        action: DemoActionType,
        appName: String? = nil,
        url: String? = nil,
        target: DemoTarget? = nil,
        text: String? = nil,
        keys: [String]? = nil,
        deltaY: Double? = nil,
        command: String? = nil,
        waitMs: Int64? = nil,
        pauseAfterMs: Int64? = nil,
        smoothMoveMs: Int64? = nil,
        zoom: Bool? = nil
    ) {
        self.id = id
        self.chapter = chapter
        self.narrate = narrate
        self.action = action
        self.appName = appName
        self.url = url
        self.target = target
        self.text = text
        self.keys = keys
        self.deltaY = deltaY
        self.command = command
        self.waitMs = waitMs
        self.pauseAfterMs = pauseAfterMs
        self.smoothMoveMs = smoothMoveMs
        self.zoom = zoom
    }
}

/// 声明式 AI 自动演示录屏脚本。
public struct DemoScript: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var title: String
    public var mode: DemoExecutionMode
    public var preset: DemoCanvasPreset
    public var fps: Int
    public var stageWidth: Int
    public var stageHeight: Int
    public var initialURL: String?
    public var captureSystemAudio: Bool
    public var countdownSeconds: Int
    public var voiceover: DemoVoiceoverConfig
    public var avatar: DemoAvatarConfig
    public var postProcess: DemoPostProcessConfig
    public var steps: [DemoStep]

    public init(
        schemaVersion: Int = AppConstants.schemaVersion,
        title: String,
        mode: DemoExecutionMode = .desktop,
        preset: DemoCanvasPreset = .hd1080,
        fps: Int = AppConstants.defaultFrameRate,
        stageWidth: Int = 1280,
        stageHeight: Int = 720,
        initialURL: String? = nil,
        captureSystemAudio: Bool = false,
        countdownSeconds: Int = 2,
        voiceover: DemoVoiceoverConfig = DemoVoiceoverConfig(),
        avatar: DemoAvatarConfig = DemoAvatarConfig(),
        postProcess: DemoPostProcessConfig = DemoPostProcessConfig(),
        steps: [DemoStep]
    ) {
        self.schemaVersion = schemaVersion
        self.title = title
        self.mode = mode
        self.preset = preset
        self.fps = fps
        self.stageWidth = stageWidth
        self.stageHeight = stageHeight
        self.initialURL = initialURL
        self.captureSystemAudio = captureSystemAudio
        self.countdownSeconds = countdownSeconds
        self.voiceover = voiceover
        self.avatar = avatar
        self.postProcess = postProcess
        self.steps = steps
    }
}

/// 脚本静态校验器（供 `--dry-run` 与执行前预检）。
public enum DemoScriptValidator {

    public static func validate(_ script: DemoScript) -> [String] {
        var errors: [String] = []
        if script.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("脚本缺少 title")
        }
        if script.steps.isEmpty {
            errors.append("steps 不能为空，至少包含 1 个演示步骤")
        }
        if script.fps < 15 || script.fps > 60 {
            errors.append("fps 必须在 15–60 之间，当前为 \(script.fps)")
        }
        if script.voiceover.provider == .externalCommand,
           (script.voiceover.commandTemplate ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("voiceover.provider 为 external_command 时必须提供 commandTemplate")
        }
        if script.voiceover.provider == .audioFile,
           (script.voiceover.audioFilePath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("voiceover.provider 为 audio_file 时必须提供 audioFilePath")
        }
        if script.avatar.enabled {
            switch script.avatar.mode {
            case .videoFile:
                if (script.avatar.videoPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errors.append("avatar.enabled=true 且 mode=video_file 时必须提供 videoPath")
                }
            case .externalCommand:
                if (script.avatar.commandTemplate ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errors.append("avatar.enabled=true 且 mode=external_command 时必须提供 commandTemplate")
                }
            }
        }
        for (idx, step) in script.steps.enumerated() {
            let prefix = "steps[\(idx)] (\(step.action.rawValue))"
            switch step.action {
            case .launchApp:
                if (step.appName ?? "").isEmpty { errors.append("\(prefix) 缺少 appName") }
            case .click, .doubleClick, .rightClick, .move:
                let hasXY = step.target?.x != nil && step.target?.y != nil
                let hasOCR = !(step.target?.ocrText ?? "").isEmpty
                if !hasXY && !hasOCR {
                    errors.append("\(prefix) 必须提供 target.(x, y) 或 target.ocrText")
                }
            case .typeText:
                if (step.text ?? "").isEmpty { errors.append("\(prefix) 缺少 text") }
            case .hotkey:
                if (step.keys ?? []).isEmpty { errors.append("\(prefix) 缺少 keys") }
            case .webOpen:
                if (step.url ?? "").isEmpty { errors.append("\(prefix) 缺少 url") }
            case .webClick:
                if (step.target?.selector ?? "").isEmpty { errors.append("\(prefix) 缺少 target.selector") }
            case .webType:
                if (step.target?.selector ?? "").isEmpty || (step.text ?? "").isEmpty {
                    errors.append("\(prefix) 缺少 target.selector 或 text")
                }
            case .shell:
                if (step.command ?? "").isEmpty { errors.append("\(prefix) 缺少 command") }
            case .wait, .scroll, .webScroll:
                break
            }
        }
        return errors
    }
}
