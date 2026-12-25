# 交接：对标 Oil Studio 核心能力增强与 macOS 15 CI 修复（2026-12-24）

## 背景
基于对 Oil Studio 客户端与开源仓库 `oil-oil/oil-studio-skill` 的完整拆解，在不修改 `schemaVersion = 1`、不改变锁定决策（D1–D15）及 `timeline.json` 严格白名单的前提下，将最核心且高性价比的功能补齐到 FocusCut，并修复此前 `main` 上已红灯的 GitHub Actions `macos-15` 编译错误（run `51601601352`）。

## 完成内容
1. **修复 macOS 15 CI 编译阻断项**：
   - `Render/Compositor/FocusCutVideoCompositor.swift`：移除存储属性 `ciContext`，改为 `Thread.current.threadDictionary` 线程本地缓存（零并发压制写法）。
2. **口头禅按整词分组检测 + 剪辑台一键清理**：
   - `FocusCutCore/Subtitles/FillerWordDetector.swift`：区分 `certain`、`contextual`、`stutter_repeat`；英文严格整词匹配（不误伤 `summer`/`other`），自动检查鼠标点击/按键重叠保护演示操作。
   - `AI/LLMClient/RoughCutService+FillerCut.swift` + `AppBridge/AppBridge+SubtitleAndAgent.swift` + `UI/State/EditorModel+Pipeline.swift` + `UI/Editor/TranscriptPane.swift`：剪辑台新增「去口头禅」按钮，CLI `rough-cut` 新增 `--fillers`。
3. **成片字幕流水线（清洗 + `.srt` + 烧录 + 自动章节）**：
   - `FocusCutCore/Subtitles/SubtitleGenerator.swift`：严格按 `.keep` 段映射到成片时间、删字即隐藏、确定性去语气词/口吃重复、整数微秒 `.srt` 格式化与 `activeCue` 查询。
   - `FocusCutCore/Subtitles/ChapterGenerator.swift`：优先复用提词器 `chapterMarkers`，兜底按长停顿分段，输出 JSON 或 YouTube/B 站时间戳。
   - `Render/Compositor/FrameCanvasOverlays.swift` + `Render/Exporter/ExportService.swift` + `UI/State/ExportModel.swift` + `UI/Editor/StylePane.swift`：支持 `.srt` 导出与 CoreText 成片字幕烧录（预览与导出一致）。
4. **源像素级隐私区域打码**：
   - `FocusCutCore/ProjectModel/Redaction.swift` + `ProjectPackage.loadRedactions/saveRedactions`（独立 `data/redactions.json`）+ `FrameCanvasOverlays.drawRedactions`（`mosaic` / `blur` / `solid`，在缩放链路内渲染，推近时同步跟随）。
5. **交互与画面打磨**：
   - `CursorSmoother`：支持静止超过 2.5s 后平滑淡出（`cursorIdleFadeEnabled`）。
   - `FrameCanvasRenderer`：支持镜头推近时人像画中画自动平滑缩小避让（`portraitShrinkOnZoom`）。
   - `ZoomClusterer`：新增可选滚动附近点击过滤（`filterScrollClicks`）与最短停留时长过滤（`minDurationUs`）。
6. **无操作空档检测与裁剪**：
   - `FocusCutCore/SilenceSnap/IdleGapDetector.swift`：保留口播词与键鼠活跃区间，安全收紧长空档并过 D8 `EDLValidator`。
7. **BYOA Agent 协议层 + 多模态取证 + 自动录屏 Skill**：
   - `FocusCutCore/Agent/ProjectContextExporter.swift`（SHA-256 双指纹 + 语句/活动/口头禅/空档/章节上下文）
   - `FocusCutCore/Agent/EditProposalModels.swift` & `EditProposal.swift`（双指纹乐观锁、`>30s`/操作重叠/低置信度风控标记、D5 快照 + D8 校验落盘）
   - `FocusCutCore/Agent/ProjectAuditor.swift`（媒体/EDL/爆音/缩放节奏/打码/残留体检）
   - `Render/Audit/FrameAuditRenderer.swift`（`frame --zoom-none --ocr`、1600px `storyboard` 音画长图、`cut-preview` 接缝 WAV）
   - `focuscut-cli/`：新增 10 个子命令（`context`、`plan`、`audit`、`subtitles`、`chapters`、`idle`、`frame`、`storyboard`、`cut-preview`、`declare-click`）及 `export --format srt`。
   - `skills/focuscut/`：`SKILL.md`（含外部写实数字人合轨指引）、`scripts/verify_plan.py`、`scripts/record_stage.swift`、`tests/test_verify_plan.py`。

## 未做与边界
- 未内置 21 款本地 3D 换头虚拟头像（需要外部 3D 美术资产与 52-Blendshape 绑定），写实数字人采用「添摄像头导入人像视频 + 换配音」合轨流程。
- 未添加 Windows 支持（遵守 `idea-brief.md` 锁定边界）。
- `schemaVersion` 保持 `1`，未改 `docs/spec.md` §5/§6、`media/` 只读规则及 `TimelineStructureCheck` 白名单。

## 验证结果
- 本地（Linux VM）：`python3 -B -m unittest discover -s skills/focuscut/tests -v` 全部通过；静态规则校验（400 行、UI 禁 import、零并发压制、`git diff --check`）通过。
- 远端 macOS 15 CI：详见 PR 对应的 GitHub Actions `FocusCut macOS CI` 运行结果。
