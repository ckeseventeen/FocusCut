# 交接：PR #1 合并、提词器全文防截断升级与 CI 加固（2026-12-25）

## 完成内容
1. **合并 PR #1（`feat/oil-studio-parity` → `main`，merge commit `b08107a`）**：
   - 将 Oil Studio 对标增强及 `FocusCutVideoCompositor` macOS 15 并发修复合入 `main`。
2. **合入完整版隐身提词器升级（取代 `a4103a3` 的 3 行截断方案）**：
   - 默认浮窗 `580×220`，新增 `紧凑(480×170) / 标准(580×220) / 宽大(720×300)` 预设、字号步进（`13–26 pt`）、关闭点击穿透后支持直接拖边缘缩放（`420–960 × 140–520`）。
   - `TeleprompterHUDView` 改为 `ScrollViewReader` + 全文无 `.lineLimit` 换行滚屏聚焦当前句，并支持点击句子跳转与顶栏进度计数。
   - `ScriptDocument` 对超过 56 字的无句末标点长句按逗号软拆分；`FlowLayout` 按容器宽测量防止提纲词横向溢出。
   - 新增单测 `overlongCommaSentenceSoftSplit`。
3. **拆分接近 400 行的文件并修复 280pt 窄栏布局**：
   - `Render/Audit/FrameAuditRenderer.swift`（399 行）拆出 `FrameAuditModels.swift`。
   - `UI/Editor/TranscriptPane.swift`（393 行）拆出 `TranscriptToolbarView.swift`，操作按钮改用 `FlowLayout` 自动换行容纳「脚本粗剪 / 去口头禅 / 去静音」。
4. **扩充 macOS CI 测试覆盖（`.github/workflows/ci.yml`）**：
   - 新增 `skills/focuscut/tests` Python 单测，以及不依赖硬编码器的 `FocusCutAppTests` 套件（`AppStateLogicTests`、`TimelineAndSettingsTests`、`RecorderAndLibraryTests`）。

## 验证
- 本地检查（Linux VM）：Python 单测 5/5、`UI/` 零底层 import、零并发压制注解、全部 `.swift` ≤ 400 行、`git diff --check` 全部通过。
- 远端 macOS 15 CI：推送后查看 GitHub Actions 结果。
