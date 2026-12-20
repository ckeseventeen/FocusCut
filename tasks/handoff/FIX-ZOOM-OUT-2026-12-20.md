# 交接：剪辑台画面缩放无法缩小（2026-12-20）

- 用户反馈：剪辑台「缩放」只能放大不能缩小，没有可用的缩小入口。
- 原因：缩放轨只有「+ 新增缩放」按钮；调倍数只藏在右键菜单，且预设只有 1.4/1.6/2.0/2.4，没有缩小一档的操作，也没有可见的检查器。核心插值（`ZoomEvaluator`）本身正常，缩放块结束时会推回 1.0。
- 做了什么：
  - `UI/Editor/PreviewCanvas.swift`：预览区底部的 `1.6×` 徽章改为可交互的 `[-  1.6×  +]` 胶囊（支持点 `-` 缩小、`+` 放大、点倍数展开预设与删除菜单）。
  - `UI/Editor/TimelineBar.swift`：时间轴左侧「缩放」轨头在 `+` 旁新增 `-` 按钮；点 `+` 时若播放头已在缩放块内则放大一档，否则新增缩放；右键菜单也支持缩小/放大。
  - `UI/Editor/ZoomInspectorSection.swift`：右侧样式栏顶部「画面缩放」分组，提供缩小/放大、预设倍数、设焦点与删除。
  - `UI/State/EditorModel+TimelineActions.swift`：`stepZoomScale` 缩小到 ≤ 1.0× 时直接移除该缩放块恢复原大小（可 ⌘Z 撤销）；新增 `zoomInOrAddAtPlayhead()` 与 `activeZoom`。
  - `FocusCutCore/AppConstants.swift`（范围外，按规则常量集中存放）：新增 `zoomManualMinScale`、`zoomScaleStep`、`zoomScalePresets`。
  - 测试：`TimelineAndSettingsTests.zoomScaleCanStepDownAndUp`。
- 数据格式：未改，`scale` 仍在 schema 的 [1.0, 4.0] 内。
- 验证结果：本次在 Linux 环境修改，**未能编译和运行测试**（无 macOS / SwiftUI）。仅做了静态检查：文件均 ≤ 400 行、`git diff --check` 通过、无并发压制注解。需在 Mac 上跑 `scripts/verify.sh` 与新测试，并人工确认：预览区 `[- 1.6× +]` 与时间轴 `缩放 (-)(+)` 均可直接缩小至恢复原大小、放大、且 ⌘Z 可逐步撤销。
- 未完成 / 已知问题：没有键盘快捷键；时间轴本身的横向缩放（看细节/看全段）仍未实现。
