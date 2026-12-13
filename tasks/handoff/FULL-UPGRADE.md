# FocusCut 全量完善交接记录（2026-12-11）

## 一、完成了什么

对照 `docs/spec.md` 与 GitHub 同赛道开源标杆（QuickRecorder / OpenScreen / Reframed / Panto / Screenize / AutoCut / TightCut），补齐了全部核心逻辑、平台采集/合成/AI 管线及 5 项开源对标增强功能。

### 1. 规格同步与常量集中（Phase 0）
- 更新 `docs/idea-brief.md`、`docs/spec.md` 与 `FocusCutCore/AppConstants.swift`，纳入：独立平滑光标与点击波纹、单窗口/区域/排除窗口采集、无 LLM 一键去静音与 `⌥⌘Z` 快捷键打点缩放、键盘快捷键角标叠加、GIF 与 FCPXML 导出；所有算法与码率常数全部集中到 `AppConstants.swift`。

### 2. 纯逻辑核心层（`FocusCutCore/`，Phase 1 + T-03）
- **`ProjectModel/`**：`Style` 新增向后兼容的 `cursorEnabled`、`clickEffectEnabled`、`keystrokeOverlayEnabled`；`MouseEventType` 新增 `key_down`、`zoom_bookmark`；新增 `CaptureScope`、`CaptureConfiguration`。
- **`SilenceSnap/`**：实现 `RMSEnvelope`（10ms 窗 / 5ms 步进）、`SilenceDetector`（精确识别 ≥ 140ms 静音且边界误差 ≤ 5ms，含高底噪自适应防误报）、`CutSnapper`（±20ms 搜索吸附静音中点，硬保护保留词 ASR 边界不吃字）、`AutoSilenceCutter`（无 LLM 一键去静音）与 `AudioCrossfadeRenderer`（切点两侧强制交叉淡化）。
- **`ZoomCluster/`**：实现 `ZoomClusterer`（点击与 `zoom_bookmark` 时空聚类、自动合并过近区间、守卫 `keep` 段）、`SpringInterpolator` & `ZoomEvaluator`（临界阻尼解析弹簧函数，严格单调、0% 过冲）与 `CursorSmoother`（Catmull-Rom 平滑且最大偏离严格钳制 ≤ 1% 画布宽度，附波纹与按键叠加求值）。
- **`Snapshot/`**：实现 `TimelineSnapshotStore`（基于 `timeline.history/` 原子落盘撤销/重做，10 步撤销与初始逐字节一致，支持保留上限裁剪与 D8 校验前置）与 `MediaIntegrity`（流式 SHA-256 检验 `media/` 只读完整）。
- **`LLMProtocol/`**：实现 `LLMProvider`、`RoughCutRequest`/`RoughCutSuggestion`/`RoughCutAction`、`RoughCutApplier`（删词吸附 + 拼写修正 + EDL 校验前置）与 `LLMUsageLimiter`。
- **`Export/` & `SampleGenerator/`**：新增 `FCPXMLExporter`（FCPXML v1.10 帧精确导出）与 `DiskEstimator`（统一录制前空间估算与导出体积估算）。

### 3. 平台采集与崩溃恢复（`Capture/`，Phase 2）
- `CaptureClock`（主机单调时钟微秒换算）、`CapturePermissions`（4 项按需权限检查/申请与系统设置深链）、`DiskPreflight`（真实可用磁盘空间）。
- `ScreenCaptureSource`（ScreenCaptureKit 全屏 / 单窗口 / 区域采集、支持排除指定敏感窗口、免驱动系统音频内录、可选隐藏系统光标）。
- `IOSScreenCaptureSource`（开启 `kCMIOHardwarePropertyAllowScreenCaptureDevices` 后枚举 USB iOS 设备与内录）。
- `CameraMicCaptureSource`（摄像头含连续互通相机 + 麦克风 48kHz 24-bit PCM 流式写盘，排序优先桌面麦）。
- `MouseKeyEventTap`（`CGEvent.tapCreate` + 60Hz 定时兜底，支持 `⌘⇧2` 停止、`⌥⌘Z` 缩放打点与快捷键记录，append-only JSONL 落盘）。
- `FragmentedAssetWriter`（`AVAssetWriter` 每 2 秒写入分片 + `StreamingWaveWriter` 实时落盘）、`RecordingSession` 与 `CrashRecovery`（强杀中断后自动修复 WAV 头、测量媒体真实时长、清理残缺 JSONL、重建有效 EDL 并恢复到 `ready`）。

### 4. 合成渲染、人像分割与导出（`Render/`，Phase 3）
- `PortraitSegmenter`（Vision 人像分割 `blur_background` / `circle` / `off`）。
- `FrameCanvasRenderer`、`FrameCanvasPrimitives`、`FrameBackdropCache`、`FocusCutVideoCompositor`、`SequentialVideoFrameCursor`：支持壁纸/留白/圆角/阴影/弹簧缩放/平滑光标/点击波纹/iOS 套壳/人像/快捷键角标，静态底板缓存 + 零拷贝 `CVPixelBuffer` 直接光栅化。
- `VideoExporter` & `AudioFeedPump`：VideoToolbox 硬件编码（1080p60 H.264 / 4K60 HEVC）+ 音视频同步交织写入 + 交叉淡化 AAC 音轨。
- `GIFExporter`（15fps ImageIO 动图）与 `ExportService`（统一校验前置 + 多格式导出 + 耗时测量报告）。

### 5. AI 本机转写与 LLM 客户端（`AI/`，Phase 4）
- `OnDeviceSpeechTranscriber`（Apple 原生 `Speech` 强制 `requiresOnDeviceRecognition = true`）、`WhisperCLITranscriber`（本地 CLI 探测）、`SilenceFallbackTranscriber` 与 `TranscriptionService`。
- `KeychainAPIKeyStore`（macOS Keychain 安全存取，绝不进仓库/工程包）与 `OpenAICompatibleLLMClient` & `RoughCutService`（支持离线去静音与在线重试/限流粗剪）。

### 6. CLI 全 8 子命令、`AppBridge` 与真实 UI 打通（Phase 5）
- `focuscut-cli` 全部 8 个子命令（`inspect`、`validate`、`measure-sync`、`measure-cuts`、`transcribe`、`rough-cut`、`export`、`make-sample`）全面可用，stdout 输出纯净 JSON。
- 新增 `AppBridge/`（`AppRuntimeBridge` + `AppBridge+Preview`）将采集、渲染、AI 桥接到 `UI/`，保持 `UI/` 目录 0 处底层音视频框架 import。
- 更新 `UI/`：物理弹簧预览缩放、真实帧与光标/波纹/按键渲染、样式面板交互胶囊开关、文稿区正常滚动与离线截图双模式、一键去静音与 D11 隐私确认条、2×2 多格式导出面板、工程列表打开与崩溃恢复按钮、动态菜单栏录制状态与窗口选择/排除。

## 二、验证实测数据

- `swift test`：**98 tests in 11 suites passed（1.78s）**，覆盖 T-03 全部标准、10 步撤销逐字节一致、MediaIntegrity SHA-256 与向后兼容。
- CLI 20 秒合成样本实测：
  - `1080p 60fps MP4`（1200 帧 + 交织 AAC 音轨）：**6.337 秒（189.36 fps）**，产出约 1.0 MB；
  - `GIF`（300 帧）：**1.321 秒（227.10 fps）**，产出约 115 KB；
  - `FCPXML`：**1 ms**，产出约 1.1 KB。
- `scripts/verify.sh`：7/7 全绿通过（`ALL CHECKS PASSED`），包含全部静态规范（单文件 ≤ 400 行、零并发压制、UI 零音视频底层 import）、`media/` 剪辑导出前后 SHA-256 逐字节一致、MP4 音视频双轨验证、以及 42 张 `docs/ui-refs/` 截图同步校验。

## 三、待人工真机验证项

受无交互显示硬件与权限弹窗约束，以下 4 项需你本机实际使用验证：
1. 在系统设置授予屏幕录制、摄像头、麦克风、辅助功能 4 项权限后，触发真实录制、暂停/恢复与停止；
2. 插入 USB iPhone/iPad 并点「信任此电脑」，验证 `IOSScreenCaptureSource` 画面与内录对齐；
3. 真机录屏途中对 FocusCut 进程执行 `kill -9`，重新打开工程列表点「恢复」验证崩溃恢复；
4. 在「样式」与「布局方案（A/B/C）」里挑选最终界面风格，并如需要在线大模型粗剪时在钥匙串配置 API Key。
