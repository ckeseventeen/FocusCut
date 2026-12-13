# FocusCut 产品规格

> 本文件是唯一权威来源。任务卡只引用本文件的章节，不复制内容。修改第 5 节“锁定决策”必须先经人批准。
> 原始设计文档见 docs/design-doc-v1.md。本文件与设计文档冲突时，以本文件为准。

## 1. 目标与核心假设

**一句话目标**：让技术分享者录一次屏，就能得到一条分轨可反悔、缩放自动、口误已剪干净的成片。

**核心假设**（假设不成立，后续功能都没有意义）：

1. **分轨录制在 macOS 上能稳定跑通**——Mac 屏幕（ScreenCaptureKit）、USB 连接的 iPhone/iPad 屏幕（CoreMediaIO）、摄像头含连续互通相机（AVFoundation）、麦克风四路可以同时采集，且各轨时间基准能对齐到 1 帧以内。
2. **后期合成比实时录制更省事**——录的时候只管录，缩放、布局、人像位置全部留到后期由 `timeline.json` 决定，这样重录成本高的问题就不存在了。
3. **文本粗剪的切点可以做到听不出痕迹**——词级时间戳只用来判断"删不删"，刀位由音频能量包络决定，切点两侧加交叉淡化。

**假设 1 不成立时的退路**：放弃 iOS 屏幕采集，退化成"Mac 屏幕 + 摄像头 + 麦克风"三路（Screen Studio 的能力范围），其余功能不受影响。

## 2. 用户与场景

见 docs/idea-brief.md。这里补充确认单里没写到的细节：

- 用户自己就是内容生产者，不需要协作、评论、审批。
- 录屏内容以代码、终端、设计稿、App 演示为主，屏幕文字小是常态，所以缩放是刚需而不是装饰。
- 一次录制的时长从 2 分钟到 60 分钟不等，60 分钟的 4K 60fps 素材体积需要实测（见 §8 A3）。
- 用户会在录完之后当天剪完并导出，不做长期归档管理。

## 3. MVP 范围

| 功能 | 说明 | 版本 |
|---|---|---|
| 菜单栏录制器 | 多选画面源（全屏/单窗口/区域 + 排除指定窗口）、摄像头、麦克风；开始/停止；全局快捷键停止 | MVP |
| 分轨采集与落盘 | 每路源独立文件，写入 `.focuscut` 工程包；统一主机时钟算 `startOffsetUs` | MVP |
| 鼠标与按键事件录制 | 事件驱动 + 定时兜底；归一化坐标；点击、拖拽、滚轮、`key_down` 快捷键、`zoom_bookmark` 打点 | MVP |
| 崩溃恢复 | 录制前先写工程元信息；事件 JSONL 流式追加；异常中断后能重新打开 | MVP |
| 合成渲染管线 | 背景 + 留白 + 圆角投影；弹簧自动缩放；独立平滑光标与点击波纹；快捷键角标叠加；人像层（虚化 / 抠图）；iOS 套壳 | MVP |
| 导出 | VideoToolbox 硬件编码 1080p / 4K 60fps MP4、GIF 动图、FCPXML；导出失败可重试 | MVP |
| 磁盘空间预检 | 录制前按分辨率、帧率、编码估算所需空间，不足时阻止开始 | MVP |
| 本地转写 | 本机离线语音转写生成字级时间戳文稿，支持 Whisper CLI 外部加速与静音提取兜底 | MVP |
| 一键去静音与 LLM 语义粗剪 | 支持纯本地一键切除长静音，以及云端 LLM 生成 `timeline.json` 的 cut 标记与名词修正 | MVP |
| 文本驱动剪辑台 | 左侧逐字稿、中间预览、右侧样式、底部时间条；删字即删画面 | MVP |
| 切点安全 | 刀位吸附到静音段；切点两侧强制交叉淡化；气口向静音段内部取 | MVP |
| EDL 校验器 | 范围、单调、不重叠、引用存在四项校验，不通过不落盘 | MVP |
| 撤销 | 每次改动 `timeline.json` 前留快照，可回退 | MVP |
| AI B-roll 生成与 Ken Burns 动效 | 生图 / 生视频 API 调用与挂载 | v0.2 |
| 字幕烧录与 .srt 导出、YouTube 章节 | CoreText 渲染 + 导出 | v0.2 |
| 多屏布局预设切换 | `split_mac_ios`、`portrait_full` | v0.2 |
| iOS 横竖屏旋转平滑适配 | MVP 只支持录制开始时固定的朝向 | v0.3 |
| 本地大模型粗剪 | MLX / Ollama，文稿不出本机 | v0.3 |
| 工程包损坏修复工具 | 校验与修复损坏的工程包 | v0.3 |
| 云端存储、账号、协作 | — | 不做 |
| Windows / Web 版本 | — | 不做 |
| 直播推流、弹幕 | — | 不做 |
| 通用视频编辑器（多轨调色、关键帧曲线、混音台） | — | 不做 |
| 素材商店、模板市场 | — | 不做 |
| 自动上传到任何平台 | — | 不做 |

## 4. 验收指标

| 指标 | 目标值 | 验证方式 | 谁验证 |
|---|---|---|---|
| 各轨时间偏移 | 合成后音画偏移 ≤ 1 帧（60fps 下 16.7ms） | `swift run focuscut-cli measure-sync --project <样本>` 输出 JSON | 自动 |
| 崩溃恢复 | 录制中 `kill -9` 后工程包可打开，媒体时长损失 ≤ 2 秒 | `scripts/crash-recovery-test.sh` 杀进程后跑 `focuscut-cli inspect` | 自动 |
| 原始素材只读 | `media/` 下所有文件的 SHA-256 在剪辑前后一致 | `scripts/verify.sh` 的媒体完整性检查 | 自动 |
| EDL 校验器 | 故意构造 4 类非法 EDL，全部被拒绝且原文件不变 | `swift test --filter EDLValidatorTests` | 自动 |
| 切点爆音 | 切点处音频峰值跳变 ≤ 3 dBFS | `focuscut-cli measure-cuts --project <样本>` 输出 JSON | 自动 |
| 切点吃字 | 切点不落在词级时间戳标注的保留词内部 | 单元测试 + 真实样本人工听 | 自动 + 人工 |
| 撤销 | 任意一次改动后撤销 10 步，状态与初始逐字节一致 | `swift test --filter TimelineSnapshotTests` | 自动 |
| 磁盘预检 | 剩余空间不足时拒绝开始录制并给出所需数值 | 单元测试 + 人工确认提示文案 | 自动 + 人工 |
| 权限被拒 | 4 项权限逐一拒绝，App 不崩溃，对应功能就地提示 | 人工逐项测试 | 人工 |
| 4K 60fps 导出耗时 | 1 分钟素材导出耗时 ≤ 3 分钟 | `focuscut-cli export --measure` 输出 JSON | 自动 |
| 开录耗时 | 从点开菜单栏到开始录制 ≤ 30 秒 | 人工计时 | 人工 |
| 粗剪效率 | 10 分钟口播，粗剪加微调 ≤ 15 分钟 | 人工计时 | 人工 |
| 手机端可读性 | 缩放后代码字号在 1080p 成片上 ≥ 24px 等效 | 人工看导出的成片 | 人工 |

## 5. 锁定决策

改动任何一条都必须先经人批准，并同步更新本节和 `schemaVersion`。

| 编号 | 决策 | 要点 | 白话解释 |
|---|---|---|---|
| D1 | 工程包格式与版本 | `.focuscut` 是 macOS Document Package；`project.json` 与 `timeline.json` 都带 `schemaVersion`，从 1 开始；每次格式变更必须写迁移函数，旧工程能升级到新版本 | 格式变了，老工程还能打开 |
| D2 | 时间基准 | 全部用整数微秒（`Int64`），禁止浮点秒；JSON 字段名统一以 `Us` 结尾 | 时间用整数存，不会累积误差 |
| D3 | 单一时间参考系 | `timeline.json` 里所有时间都是**源时间**（媒体时间）；时间线时间由 segments 推导，不落盘 | 剪掉一段之后，其他标记不会错位 |
| D4 | 原始素材只读 | `media/` 下的文件永不被修改；打开工程时校验 SHA-256；派生数据（降噪、标准化、遮罩缓存、缩放区间）一律写 `derived/` | 原始录的东西永远不动 |
| D5 | 原子写入与撤销 | 所有 JSON 写入走"临时文件 + rename"；每次改动 `timeline.json` 前在 `timeline.history/` 留快照；撤销基于快照 | 写一半崩溃不会损坏工程，改错了能退回去 |
| D6 | 崩溃恢复 | 录制开始前先原子写入 `project.json`（`state: recording`）；鼠标事件用 append-only 的 JSONL 流式追加；视频用 AVAssetWriter 分片写入（2 秒一个片段）；Finalizing 阶段补齐并把 `state` 改成 `ready` | 录到一半断电，已录的还能救回来 |
| D7 | 切点策略 | 词级时间戳只决定"删不删"；刀位由 `mic.wav` 的 RMS 能量包络决定，吸附到最近的静音段中点；气口向静音段内部取，以相邻保留词的 ASR 边界为硬上限；切点两侧强制交叉淡化 | 刀落在没声音的地方，不会切掉半个字 |
| D8 | EDL 校验前置 | LLM 或人工产生的 `timeline.json` 必须通过校验器（时间在源范围内、segments 单调不重叠、引用存在）才允许落盘；校验失败时保留原文件不变 | AI 给的错数据进不了工程 |
| D9 | 分发与签名 | 只给自己用，关闭 App Sandbox；开发期固定一个签名身份；签名变化导致的 TCC 授权失效用 `tccutil reset` 处理并写进 pitfalls | 不上 App Store，所以可以用系统底层能力；签名别乱换 |
| D10 | 权限按需申请 | 4 项权限（屏幕录制、摄像头、麦克风、辅助功能）在第一次用到对应功能时申请；被拒绝时只在该功能旁就地提示并给替代方式，不挂首屏警告条，App 不崩溃 | 用到才问，不吓唬人 |
| D11 | 隐私与密钥 | 所有文件只存本地；API Key 存系统钥匙串，不写进代码、仓库或工程包；调用 LLM 前界面告知会上传文稿全文并允许取消；设调用次数上限 | 录的东西不外传，密钥不进仓库 |
| D12 | 并发模型 | Swift 6 严格并发；采集、渲染、界面三层通过明确的 actor 边界隔离；禁止 `@unchecked Sendable` 和 `nonisolated(unsafe)` 压制报错 | 各层各管各的，不靠压制编译器错误过关 |
| D13 | 工程配置方式 | 用 XcodeGen（`project.yml`）生成 `.xcodeproj`；`.xcodeproj` 不进仓库；AI 只改 `project.yml` 和 Package.swift | AI 不用手改 Xcode 工程文件 |
| D14 | 录制状态可见 | 录制中菜单栏图标和屏幕指示持续显示录制状态，且与实际录制状态一致；可暂停；可排除指定窗口 | 一眼能看出是不是在录 |
| D15 | LLM 服务选型 | MVP 先接一家云端 LLM，通过 `LLMProvider` 协议隔离；本地模型实现同一协议，作为 v0.3 备选 | 换服务不用改业务代码 |

## 6. 数据格式

### 6.1 工程包目录

```
2026-12-11_Demo.focuscut/
├── project.json                 # 工程元信息、轨道清单、时钟偏移、全局样式
├── media/                       # 原始素材，只读
│   ├── mac_screen.mov
│   ├── ios_screen.mov           # 可选，含 iOS 内录音频
│   ├── camera.mov
│   ├── mic.wav                  # 48kHz 24-bit PCM
│   └── sys_audio.wav            # 可选
├── data/
│   ├── mouse_events.jsonl       # append-only，每行一个事件
│   ├── transcript.json          # 字级时间戳文稿
│   └── timeline.json            # 剪辑决策表（EDL），唯一事实来源
├── timeline.history/            # 撤销快照，文件名带序号和时间戳
├── derived/                     # 派生数据，可随时删除重建
│   ├── mic_processed.wav
│   ├── silence_map.json
│   └── masks/
└── assets/                      # v0.2 的 B-roll 素材
```

### 6.2 project.json

```json
{
  "schemaVersion": 1,
  "createdAt": "2026-12-11T10:00:00Z",
  "state": "ready",
  "canvas": { "width": 3840, "height": 2160, "fps": 60 },
  "style": {
    "wallpaper": "gradient_midnight",
    "paddingPx": 64,
    "cornerRadiusPx": 20,
    "portraitMode": "blur_background",
    "iosBezelEnabled": true,
    "cursorEnabled": true,
    "clickEffectEnabled": true,
    "keystrokeOverlayEnabled": false
  },
  "tracks": [
    { "id": "t_mac", "type": "mac_screen", "file": "media/mac_screen.mov", "startOffsetUs": 0 },
    { "id": "t_ios", "type": "ios_screen", "device": "iPad Pro", "file": "media/ios_screen.mov", "startOffsetUs": 42000 },
    { "id": "t_cam", "type": "camera", "device": "iPhone 16 Pro (Continuity)", "file": "media/camera.mov", "startOffsetUs": 18000 },
    { "id": "t_mic", "type": "microphone", "device": "Shure MV7", "file": "media/mic.wav", "startOffsetUs": 0 }
  ],
  "sourceDurationUs": 1265400000
}
```

`state` 取值：`recording` → `finalizing` → `ready`；录制中断时停在 `recording`，恢复流程负责补齐。

### 6.3 timeline.json

所有时间字段都是**源时间**，单位微秒。

```json
{
  "schemaVersion": 1,
  "segments": [
    {
      "id": "seg_0001",
      "sourceStartUs": 1250000,
      "sourceEndUs": 14800000,
      "status": "keep",
      "reason": "核心开场讲解",
      "layout": "mac_with_pip",
      "audioFadeUs": 15000
    },
    {
      "id": "seg_0002",
      "sourceStartUs": 14800000,
      "sourceEndUs": 18400000,
      "status": "cut",
      "reason": "口误重说 + 1.2s 静音气口"
    }
  ],
  "zooms": [
    {
      "id": "zoom_0001",
      "sourceStartUs": 4200000,
      "sourceEndUs": 8500000,
      "targetPoint": { "x": 0.65, "y": 0.32 },
      "scale": 1.8,
      "easing": "spring"
    }
  ]
}
```

**约束**（校验器强制）：
- `segments` 按 `sourceStartUs` 升序，相邻段首尾相接，不重叠、不留空洞
- 所有 `sourceStartUs` / `sourceEndUs` 在 `[0, sourceDurationUs]` 内，且 `start < end`
- `zooms` 的区间必须落在某个 `status: keep` 的 segment 内（落在 cut 段里的缩放无效）
- `targetPoint` 的 x、y 在 `[0.0, 1.0]`，`scale` 在 `[1.0, 4.0]`
- `status` 取值：`keep` / `cut`
- `layout` 取值：`mac_with_pip` / `ios_showcase`（MVP 只有这两种；`split_mac_ios`、`portrait_full` 留到 v0.2）

### 6.4 mouse_events.jsonl

每行一个 JSON 对象，append-only，录制中持续追加：

```json
{"tUs": 1250000, "type": "move", "x": 0.412, "y": 0.633}
{"tUs": 1302000, "type": "left_down", "x": 0.412, "y": 0.633}
{"tUs": 1348000, "type": "left_up", "x": 0.415, "y": 0.631}
{"tUs": 1400000, "type": "scroll", "x": 0.415, "y": 0.631, "deltaY": -3}
{"tUs": 1520000, "type": "key_down", "x": 0.415, "y": 0.631, "keyCombo": "⌘K"}
{"tUs": 1680000, "type": "zoom_bookmark", "x": 0.415, "y": 0.631}
```

`tUs` 是主机时钟时间戳换算到媒体时间后的微秒值。坐标是相对捕获源的归一化值；`cursorEnabled`、`clickEffectEnabled`、`keystrokeOverlayEnabled` 及 `key_down`、`zoom_bookmark` 均向后兼容，缺失时按默认值处理。

### 6.5 transcript.json

```json
{
  "schemaVersion": 1,
  "language": "zh",
  "model": "openai_whisper-large-v3",
  "words": [
    { "text": "今天", "startUs": 1250000, "endUs": 1520000, "confidence": 0.94 }
  ],
  "silences": [
    { "startUs": 14800000, "endUs": 16000000 }
  ]
}
```

## 7. 模块划分

### 7.1 纯逻辑模块（无系统依赖，`swift test` 几秒跑完）

| 模块 | 职责 |
|---|---|
| `FocusCutCore/Time` | 微秒时间类型、换算、范围运算 |
| `FocusCutCore/ProjectModel` | `project.json` / `timeline.json` / `transcript.json` 的 Codable 模型 |
| `FocusCutCore/EDLValidator` | 四项校验，输出结构化错误 |
| `FocusCutCore/SilenceSnap` | RMS 能量包络计算、静音段提取、刀位吸附 |
| `FocusCutCore/ZoomCluster` | 鼠标事件空间聚类、缩放区间生成、弹簧插值 |
| `FocusCutCore/Snapshot` | 快照写入、撤销栈 |
| `FocusCutCore/LLMProtocol` | `LLMProvider` 协议与请求 / 响应模型 |

### 7.2 平台集成层（依赖系统框架，需要真实设备验证）

| 模块 | 职责 |
|---|---|
| `Capture/ScreenCapture` | ScreenCaptureKit 采集 Mac 屏幕与系统音频 |
| `Capture/IOSCapture` | CoreMediaIO + AVFoundation 采集 USB iOS 屏幕与内录 |
| `Capture/CameraMic` | AVFoundation 摄像头（含连续互通相机）与麦克风 |
| `Capture/MouseTap` | CGEventTap 鼠标事件 |
| `Capture/Writer` | AVAssetWriter 分片写入与工程包落盘 |
| `Render/Compositor` | AVVideoCompositing 实现，图层合成 |
| `Render/Portrait` | Vision 人像分割 |
| `Render/Exporter` | VideoToolbox 硬件编码导出 |
| `AI/Whisper` | WhisperKit 封装 |
| `AI/LLMClient` | 云端 LLM 调用、钥匙串取 Key、调用上限 |

### 7.3 界面（SwiftUI）

| 模块 | 职责 |
|---|---|
| `UI/MenuBar` | 菜单栏录制器 |
| `UI/Editor` | 文本驱动剪辑台（文稿区、预览画布、样式面板、时间条） |
| `UI/Export` | 导出面板与进度 |
| `UI/Permissions` | 权限状态与就地提示 |

### 7.4 命令行入口

`focuscut-cli`，AI 自验证的主要通道：

| 子命令 | 作用 |
|---|---|
| `inspect` | 打印工程包结构、状态、轨道清单 |
| `validate` | 校验 `timeline.json`，输出结构化错误 |
| `measure-sync` | 测量各轨时间偏移，输出 JSON |
| `measure-cuts` | 测量切点处音频峰值跳变，输出 JSON |
| `transcribe` | 对 `mic.wav` 跑本机转写（支持 `--engine auto\|apple\|whisper\|silence`），写 `transcript.json` |
| `rough-cut` | 支持 `--offline` 一键去静音，或调用 LLM 生成粗剪 EDL 并过校验 |
| `export` | 导出成片（支持 `--format mp4\|gif\|fcpxml`、`--preset 1080p\|4k`、`--out`），可选 `--measure` 输出耗时 JSON |
| `make-sample` | 生成合成样本工程包（已知正确答案） |

### 7.5 常量

`AppConstants.swift` 集中声明：默认帧率、音频淡化时长、气口取值范围、缩放上下限、聚类半径与时间窗、快照保留数量。业务代码和测试都从这里取，禁止硬编码。

## 8. 待验证假设

| 编号 | 假设 | 验证任务 | 结论 |
|---|---|---|---|
| A1 | USB 连接的 iPhone/iPad 能通过 CoreMediaIO 稳定采集屏幕画面与内录音频，且能在采集开始前拿到设备 | T-05 技术验证 | 待验证 |
| A2 | Vision 人像分割在 4K 60fps 导出时逐帧 `.accurate` 的耗时可接受（1 分钟素材导出 ≤ 3 分钟） | T-06 技术验证 | 待验证 |
| A3 | 4K 60fps ProRes 422 LT 一小时素材的体积在可接受范围，磁盘预检的估算公式能算准 | T-07 技术验证 | 待验证 |
| A4 | WhisperKit 词级时间戳在本项目目标素材上的系统性偏移量，以及吸附策略能否完全消除切点吃字 | T-08 技术验证 | 待验证 |
| A5 | 免费签名在 macOS 本地运行时不会 7 天过期；签名变化导致的 TCC 授权失效可用 `tccutil reset` 恢复 | W0 人工准备时实测 | 待验证 |
| A6 | CGEventTap 在辅助功能权限下能稳定拿到鼠标事件，事件驱动 + 定时兜底的丢事件率可接受 | T-09 技术验证 | 待验证 |
| A7 | 麦克风采集延迟（尤其蓝牙设备）能被 `startOffsetUs` 补偿到 1 帧以内 | T-05 技术验证中一并测量 | 待验证 |
| A8 | 云端 LLM 的 Structured Outputs 能稳定返回可校验的 EDL；失败时重试策略有效 | W2 最短链路中验证 | 待验证 |
