# FocusCut — macOS 原生多源录屏与 AI 智能剪辑软件详细设计文档

版本：v1.0
目标平台：macOS 14.0 (Sonoma) 及以上（优先优化 Apple Silicon M 系列芯片）
核心技术栈：Swift 6 + SwiftUI + ScreenCaptureKit + AVFoundation + CoreMediaIO + Vision + CoreImage/Metal + WhisperKit

## 1. 产品定位与核心目标

FocusCut 是一款专为技术分享、产品演示、独立开发者及知识博主打造的 macOS 原生录屏与 AI 剪辑软件。

### 解决的核心痛点（对比 OBS）

分轨录制，后期可反悔：屏幕、摄像头、iPhone/iPad 画面、麦克风人声与鼠标轨迹完全独立保存，后期随时调整人像位置、大小或隐藏，不压死画布。

自动聚焦缩放：录制时记录鼠标轨迹与点击事件，后期自动生成弹簧物理缓动缩放，手机端也能看清代码与小字。

原生端侧人像处理：基于 Apple Vision 框架，无需绿幕即可实现高质量背景虚化、人像抠图与圆角画中画。

无缝接入 iPhone / iPad：原生支持 iPhone 连续互通相机（无线/有线拍人像或俯拍）以及 USB 直连录制 iPhone/iPad 纯净屏幕与系统声音。

AI 驱动的文本剪辑与 B-roll：本地离线转写字级文稿，由大模型自动剔除口误、重复句和多余气口，并按语义生成/挂载 AI 视觉素材（B-roll）。

## 2. 系统总体架构

系统分为五层：

UI 交互层 (SwiftUI)：菜单栏极简录制器、文本驱动剪辑台、实时合成预览、导出面板。

AI 智能决策层 (Local + API)：WhisperKit 离线转写 → LLM 语义粗剪/EDL 生成 → B-roll 生图/生视频。

工程数据层 (.focuscut Package)：通过非破坏性读写 JSON 管理 project.json、mouse_events.json、transcript.json、timeline.json 以及 media/ 和 assets/。

多源分轨采集引擎 (Capture)：Mac 屏幕 (ScreenCaptureKit)、iOS 屏幕 (CoreMediaIO + AVFoundation)、相机/麦 (AVFoundation 含 Continuity Camera)、鼠标轨迹 (CGEventTap + 统一主机时钟)。

合成与渲染引擎 (Render)：CoreImage + Metal 渲染管线、Apple Vision 人像分割、弹簧插值与贝塞尔平滑缩放、VideoToolbox (HEVC) 硬件加速导出。

## 3. 工程文件与数据模型规范

采用 macOS Document Package 形式，每次录制生成一个 .focuscut 文件夹（Finder 中显示为单文件），永不破坏原始素材。

### 3.1 目录结构

2026-12-10_Demo.focuscut/

├── project.json            # 工程元信息、轨道清单、时钟偏移量、全局样式

├── media/

│   ├── mac_screen.mov      # Mac 屏幕原始流（高码率 HEVC / ProRes 422 LT）

│   ├── ios_screen.mov      # iPhone/iPad USB 原始屏幕流（可选，含 iOS 内录音频）

│   ├── camera.mov          # 摄像头/iPhone 连续互通相机原始人像流

│   ├── mic.wav             # 麦克风独立人声（48kHz, 24-bit PCM）

│   └── sys_audio.wav       # Mac 系统内录音频（可选）

├── data/

│   ├── mouse_events.json   # 鼠标坐标、点击、滚轮时间戳流

│   ├── transcript.json     # WhisperKit 生成的字级时间戳文稿

│   └── timeline.json       # 核心剪辑决策表（EDL）

└── assets/

    └── broll_01.png / .mp4 # AI 生成的 B-roll 素材缓存

### 3.2 project.json 结构

{

  "version": "1.0",

  "createdAt": "2026-12-10T10:00:00Z",

  "canvas": { "width": 3840, "height": 2160, "fps": 60 },

  "style": {

    "wallpaper": "gradient_midnight",

    "padding": 64,

    "cornerRadius": 20,

    "portraitMode": "blur_background",

    "iosBezelEnabled": true

  },

  "tracks": [

    { "id": "t_mac", "type": "mac_screen", "file": "media/mac_screen.mov", "startOffset": 0.0 },

    { "id": "t_ipad", "type": "ios_screen", "device": "iPad Pro", "file": "media/ipad_screen.mov", "startOffset": 0.042 },

    { "id": "t_cam", "type": "camera", "device": "iPhone 16 Pro (Continuity)", "file": "media/camera.mov", "startOffset": 0.018 },

    { "id": "t_mic", "type": "microphone", "device": "Shure MV7", "file": "media/mic.wav", "startOffset": 0.0 }

  ]

}

### 3.3 timeline.json（剪辑决策表 EDL）

AI 剪辑与人工微调全部只读写此文件：

{

  "version": "1.0",

  "segments": [

    {

      "id": "seg_01",

      "sourceStart": 1.250,

      "sourceEnd": 14.800,

      "status": "keep",

      "reason": "核心开场讲解",

      "layout": "mac_with_pip",

      "audioFadeMs": 15

    },

    {

      "id": "seg_02",

      "sourceStart": 14.800,

      "sourceEnd": 18.400,

      "status": "cut",

      "reason": "口误重说 + 1.2s 静音气口"

    }

  ],

  "zooms": [

    {

      "start": 4.200,

      "end": 8.500,

      "targetPoint": { "x": 0.65, "y": 0.32 },

      "scale": 1.8,

      "easing": "spring"

    }

  ],

  "brolls": [

    {

      "id": "broll_01",

      "timelineStart": 9.000,

      "duration": 3.5,

      "assetPath": "assets/broll_01.png",

      "prompt": "Minimalist isometric diagram of server load balancing...",

      "transition": "fade_zoom"

    }

  ]

}

## 4. 核心模块详细设计

### 4.1 多源分轨采集引擎（Capture Engine）

Mac 屏幕与系统音频：使用 ScreenCaptureKit（SCStream）支持全屏、指定区域或单个应用窗口捕获，原生采集系统内录音频。

iPhone / iPad 屏幕录制（USB 有线直连）：

App 启动时调用 CoreMediaIO 开启 kCMIOHardwarePropertyAllowScreenCaptureDevices = 1。

通过 AVCaptureDevice.DiscoverySession 枚举连接在 USB 上的 iOS 设备（媒体类型 .muxed），直接采集原始分辨率画面与 iOS 内部音频。

监听 AVCaptureDevice.wasConnectedNotification / wasDisconnectedNotification，处理 USB 线松动断连，确保已录制数据安全落盘不崩溃。

摄像头与 iPhone 连续互通相机：

DiscoverySession 包含 .builtInWideAngleCamera、.external 和 .continuityCamera。

默认提示优先选用桌面麦克风，避免 iPhone 麦克风与 Mac 外放产生回声。

统一时钟同步：所有轨道以 CMClockGetHostTimeClock() 为基准，记录各自首帧 PTS，计算 startOffset 写入 project.json。

鼠标轨迹采样：通过 CGEventTap 以 60Hz 采样光标归一化坐标 (0.0~1.0)，实时记录左/右键点击与拖拽事件。

防崩溃写入：使用 AVAssetWriter 开启分片写入（movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)），每 2 秒写一次索引头，断电或闪退不丢片。

### 4.2 本地 ASR 与 AI 剪辑决策流

音频预处理：录制完成后，后台对 mic.wav 执行轻度降噪与响度标准化（-16 LUFS）。

离线字级转写：调用 WhisperKit（CoreML）在本地生成 transcript.json（精确到毫秒的词级时间戳），同时用能量阈值检测标记所有 >350ms 的静音段。

LLM 语义粗剪：将带句子编号和时间戳的精简文稿发给大模型（支持配置 Claude / Gemini / OpenAI API），通过 Structured Outputs 强制返回 JSON：

自动标记重复表达（保留最顺畅的最后一遍）、半截废话、口头禅（"嗯、那个"）及过长停顿为 cut。

同步输出修正后的专业名词拼写、按行宽断行的 .srt 字幕，以及 YouTube 章节时间戳。

听感兜底：执行剪辑时，在每个切点前后自动保留 150ms–180ms 自然呼吸气口，并强制施加 15ms 音频交叉淡化（Crossfade），彻底消除剪辑爆音。

### 4.3 AI B-roll 素材生成与挂载

在 LLM 粗剪同一次调用中，识别 3–5 处"概念抽象、纯看屏幕枯燥"的片段，输出建议插入时间点、时长（3–5 秒）和英文生图/生视频 Prompt。

用户在编辑台勾选确认后，后台并发调用生图/生视频 API，下载至 assets/ 并写入 timeline.json。

静态图片在渲染时自动叠加 Ken Burns 缓慢推拉动效，以圆角卡片或全屏淡入方式覆盖在屏幕层上方，保留原声与角落人像。

### 4.4 Metal / CoreImage 合成与渲染管线

基于自定义 AVVideoCompositing 协议实现全硬件加速渲染，图层从底到顶依次为：

背景层：渐变壁纸 / 纯色 / 网格纹理 + 四周留白（Padding）。

主画面层（Mac / iOS 屏幕）：

圆角裁剪 + 柔和投影。

自动缩放算法：对 mouse_events.json 中 3 秒内的密集点击做空间聚类，生成缩放区间；采用阻尼弹簧插值（Spring Physics）实现丝滑推拉，光标路径做贝塞尔平滑。

iOS 设备专属适配：识别到 ios_screen 时自动套上 iPhone/iPad 实体边框（Mockup Bezel）；逐帧读取画面宽高比，自动平滑适配横竖屏旋转。

多屏布局预设：支持在 timeline.json 中按片段切换布局：

mac_with_pip（Mac 屏幕 + 角落人像）

ios_showcase（居中套壳 iPhone/iPad + 角落人像）

split_mac_ios（左 Mac 代码 + 右 iPhone 实时运行效果）

portrait_full（开场/结尾全屏人像）

B-roll 层：按时间戳淡入覆盖。

人像层：读取 camera.mov，逐帧送入 VNGeneratePersonSegmentationRequest 生成人像遮罩，支持背景高斯虚化或透明抠图直出。

字幕层：CoreText 渲染高对比度字幕。

### 4.5 极简 UI 交互设计

录制态（Menu Bar 悬浮条）：常驻顶部菜单栏，极简选择「画面源（支持多选 Mac + iOS）」「摄像头」「麦克风」「开始录制」。录制时自动隐藏，支持全局快捷键（如 Cmd+Shift+2）停止。

编辑态（文本驱动工作台）：

左侧（文稿区）：Word 风格展示逐字稿，AI 建议删除的废话显示为灰色删除线，单击即可恢复或手动划选删除；行内高亮展示 B-roll 卡片。

中间（预览画布）：实时合成预览 + 极简底部时间条（仅展示缩放块、布局切换点与 B-roll 块）。

右侧（样式与导出）：一键切换壁纸、圆角、人像模式、iOS 套壳开关、字幕样式及导出规格（1080p / 4K 60fps）。

## 5. macOS 权限、签名与性能兜底

沙盒与签名：

个人自用或独立官网分发（Developer ID）直接关闭 App Sandbox（App Sandbox = NO），避免 CoreMediaIO 和全局鼠标监听受限。

个人开发阶段使用免费 Apple ID + 本地自签名证书即可无限期运行；对外发布/售卖时再购买 $99/年 Apple Developer 账号做公证（Notarization）。

权限引导页：首次启动自动检测 4 项权限（屏幕录制、摄像头、麦克风、辅助功能），未授权项提供一键跳转系统设置的按钮。

性能分级：

实时预览：画布降采样至 720p/1080p，Vision 人像分割使用 .balanced 质量。

最终导出：切换至原始 4K 分辨率，Vision 切换为 .accurate 最高精度，走 VideoToolbox 硬件编码。

## 6. 分阶段开发路线图

| 阶段 | 建议周期 | 核心交付物与验收标准 |

|---|---|---|

| Phase 1：多源分轨录制器 | 第 1 周 | 菜单栏 App，支持同时勾选 Mac 屏幕、USB iPhone/iPad 屏幕、摄像头（含 Continuity Camera）与麦克风，稳定输出 .focuscut 工程包且音画零偏移。 |

| Phase 2：渲染与导出引擎 | 第 2 周 | 跑通 Metal/CoreImage 合成管线：背景框/圆角、鼠标点击自动弹簧缩放、Vision 人像虚化/抠图、iOS 设备套壳，支持硬件加速导出 MP4。 |

| Phase 3：AI 文本粗剪 | 第 3 周 | 集成 WhisperKit 离线出逐字稿 + 大模型 API 生成 timeline.json，实现"左侧删文字、右侧跳画面"并带 15ms 防爆音导出。 |

| Phase 4：AI B-roll 与打磨 | 第 4 周+ | 接入 B-roll 自动生成与 Ken Burns 动效叠加、字幕烧录、多屏布局切换与样式预设，进入日常自用与迭代阶段。 |



## 7. 附：AI 辅助开发规范（可直接存为仓库根目录 AGENTS.md）

# FocusCut 开发规范 (AGENTS.md)

## 1. 核心架构原则

- **数据与渲染解耦**：所有剪辑、缩放、布局、B-roll 变更必须只修改 `timeline.json`，严禁修改 `media/` 下的原始音视频文件。

- **单一事实来源 (SSOT)**：所有时间基准统一使用 `CMClockGetHostTimeClock()`；全局常量（如默认帧率、音频淡化时长 15ms、气口保留 160ms）集中声明在 `AppConstants.swift`，禁止在业务代码和测试中硬编码。

- **状态机管理**：录制器（`Idle -> Preparing -> Recording -> Finalizing -> Error`）和导出器必须使用 Swift `enum` 互斥状态机，禁止堆砌多个布尔开关（如 `isRecording`, `isStopping`）。

## 2. 模块边界

按业务拆分为独立目录/子模块，单文件不超过 400 行：

- `Capture/`：ScreenCaptureKit、CoreMediaIO、AVFoundation、CGEventTap

- `Project/`：`.focuscut` 包读写与 Codable 数据模型

- `AI/`：WhisperKit 封装、LLM EDL 请求、B-roll 生成

- `Render/`：CoreImage/Metal 合成器、Vision 人像分割、弹簧缩放算法

- `UI/`：SwiftUI 视图（严禁在 View 中直接写音视频底层逻辑）

## 3. 错误处理与可观测性

- **严禁静默吞掉异常**：关键路径（文件写入、设备采集、音画导出）禁止使用 `try?` 忽略错误，必须记录结构化日志并抛出明确错误码。

- 所有音视频管线关键节点（首帧到达、写入结束、导出耗时）必须打点记录日志。

## 4. 测试与验证

- 修改非 UI 逻辑（如时间轴切割算法、鼠标聚类缩放算法、JSON 编解码）必须附带快速单元测试（运行时间 < 10 秒）。

- 音视频合成与设备采集改动必须通过真实工程样本验证，禁止仅靠 Mock 数据宣布完成。

