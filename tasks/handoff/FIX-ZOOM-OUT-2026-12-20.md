# 交接：剪辑台画面缩放无法缩小（2026-12-20）

- 用户反馈：剪辑台「缩放」只能放大不能缩小，没有可用的缩小入口。
- 原因：缩放轨只有「+ 新增缩放」按钮；调倍数只藏在右键菜单，且预设只有 1.4/1.6/2.0/2.4，没有缩小一档的操作，也没有可见的检查器。核心插值（`ZoomEvaluator`）本身正常，缩放块结束时会推回 1.0。
- 做了什么：
  - 新增 `UI/Editor/ZoomInspectorSection.swift`：右侧样式栏顶部「画面缩放」分组，对选中（或播放头所在）缩放块提供 缩小 / 放大 按钮、预设倍数、点击画面设焦点、删除。
  - `EditorModel+TimelineActions.swift`：`setZoomScale` 四舍五入到 0.1，范围改为 `[zoomManualMinScale, zoomMaxScale]` = [1.1, 3.0]；新增 `stepZoomScale(id:direction:)` 与 `activeZoom`。
  - `TimelineBar.swift` 右键菜单加「缩小 / 放大」并改用共享预设（含 1.2×）。
  - `AppConstants.swift`（范围外，按规则常量集中存放）：新增 `zoomManualMinScale`、`zoomScaleStep`、`zoomScalePresets`。
  - 测试：`TimelineAndSettingsTests.zoomScaleCanStepDownAndUp`。
- 数据格式：未改，`scale` 仍在 schema 的 [1.0, 4.0] 内。
- 验证结果：本次在 Linux 环境修改，**未能编译和运行测试**（无 macOS / SwiftUI）。仅做了静态检查：文件均 ≤ 400 行、`git diff --check` 通过、无并发压制注解。需在 Mac 上跑 `scripts/verify.sh` 与新测试，并人工确认：选中缩放块 → 右侧「缩小」使倍数 1.6→1.4→…→1.1，预览画面随之变小，⌘Z 可逐步撤销。
- 未完成 / 已知问题：没有键盘快捷键；时间轴本身的横向缩放（看细节/看全段）仍未实现。
