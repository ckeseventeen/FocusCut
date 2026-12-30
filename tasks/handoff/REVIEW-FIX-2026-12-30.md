# REVIEW-FIX-2026-12-30 — `270dccc` 第二轮审查全量修复与 CI 打包

## 范围与分支
- 分支：`fix/review-p1-p3-and-ci-package`（基于 `main` / `270dccc`）
- 目标：修复审查列出的全部 P1 / P2 / P3 问题，补齐回归测试盲区，并在 GitHub Actions CI 中新增无签名 Release `.app.zip` 打包上传。

## 已完成修复

### P1（高危）
1. **PreviewRenderWorker Actor 重入防串图与并发解帧**（`AppBridge/PreviewRenderWorker.swift`）
   - 新增 `cacheEpoch`，`resetCache()` 时自增并对所有缓存 `AVAssetImageGenerator` 调用 `cancelAllCGImageGeneration()`。
   - 每次 `await` 前后校验 `Task.isCancelled` 与 `epoch == cacheEpoch`，杜绝切工程时旧解码结果污染新工程缓存。
   - `macScreen`/`iosScreen`/`camera` 三轨改为 `async let` 并发解帧，生成器按 `"\(type.rawValue):\(url.path)"` 隔离。
   - `staticImages` 键改为标准化绝对路径，附加 inode 文件戳与 12 张 LRU 上限。
2. **撤销栈同步与 TimelineSnapshotStore 原子性**（`FocusCutCore/Snapshot/TimelineSnapshotStore.swift`、`UI/State/EditorModel+Editing.swift`、`UI/State/EditorModel+Pipeline.swift`、`UI/State/EditorModel+TimelineActions.swift`、`AppBridge/AppBridge+Preview.swift`、`AppBridge/AppBridge+SubtitleAndAgent.swift`）
   - 内部/外部提交前后对比 `latestSnapshotName`，仅在磁盘真正新增历史快照时压入 `.timelineDisk`。
   - `EditorModel.undo()` 遇到 `SnapshotError.nothingToUndo` 时防御性弹栈，杜绝永久卡死。
   - 新增 `clearRedoHistory()`，在样式/文稿/外部提交清空 `redoJournal` 时同步释放 `snapshotStore` 内存重做栈。
   - `undo()` / `redo()` 写盘前预解码校验 `.transcript` sidecar；`undo()` 先删主快照再 best-effort 删 sidecar；`commit()` / `redo()` 先更新 `redoStack` 再执行 best-effort 快照裁剪（失败仅记 warning 日志）。
3. **字幕单调性与尾词漂移钳制**（`FocusCutCore/Subtitles/SubtitleGenerator.swift`、`UI/State/EditorModel.swift`）
   - `SubtitleCue.sourceStartUs` / `sourceEndUs` 改为 `var`，`flush` 取桶内 `min`/`max`。
   - 后处理同时确保 `sourceStartUs`/`sourceEndUs` 与 `outputStartUs`/`outputEndUs` 单调不重叠。
   - `activeCue` 收敛为严格 `O(log N)` 二分查找（仅回扫相同 `sourceStartUs`）。
   - `SubtitleGenerator.generate` 与 `EditorModel.segmentIndex(containingWordAt:)` 均将词 `midpoint` 钳制到 `[0, end - 1]`。

### P2（中危）
4. **纯 O(log N) 段落查找与 O(K+B) 段落构建**（`FocusCutCore/SilenceSnap/TimelineSegmentBuilder.swift`）
   - 移除 `segment(atSourceUs:in:)` 前置全量 `isSorted` 扫描，新增 `segmentIndex(atSourceUs:in:assumeSorted:)`。
   - `buildSegments` 使用持久化单调游标 `baseKeepIdx`。
   - 修正默认理由：仅全片无剪除且覆盖 `[0, sourceDurationUs]` 时标为 `"完整片段"`，其余标 `"保留内容"`。
   - 新增 `PlaybackStepResult` 与 `nextPlayhead(from:deltaUs:in:sourceDurationUs:)`，跳过任意短 `.cut` 段。
5. **预构建 `CursorEventIndex` 消除逐帧 O(F×E) 热点**（`FocusCutCore/ZoomCluster/CursorSmoother.swift`、`Render/Compositor/FrameCanvasRenderer.swift`、`FocusCutVideoCompositor.swift`、`VideoExporter.swift`、`GIFExporter.swift`、`EditorModel.swift`、`EditorModel+Pipeline.swift`、`AppBridge+Preview.swift`）
   - 预索引点击、按键与活跃时间戳，逐帧通过二分查找求值波纹、快捷键与静止淡出。
6. **AutoSilenceCutter 双指针、移除冗余合并与 0-keep 防护**（`FocusCutCore/SilenceSnap/AutoSilenceCutter.swift`）
   - 预排序有效词并双指针推进；移除内联归并，统一交由 `TimelineSegmentBuilder.mergeCutIntervals`。
   - 防止全片静音或叠加首尾 cut 产出 0 个 `.keep` 段或非法 EDL。
7. **离线去静音 `cutCount` 口径、LLM 重试隔离与平衡 JSON 提取**（`AI/LLMClient/RoughCutService+OfflineSilence.swift`、`AI/LLMClient/OpenAICompatibleLLMClient.swift`）
   - 未新增删减时返回当前实际 `cut` 段总数。
   - `extractOuterJSONObject` 改为忽略字符串与转义的平衡括号解析，并验证 JSON 对象语法。
   - 网络错误重试使用退避休眠而不污染 Prompt；无变更时不写入多余快照。
8. **PreviewRenderWorker 章节失效、inode 戳与坏文件日志节流**（`AppBridge/PreviewRenderWorker.swift`）
   - `FileStamp` 纳入 `systemFileNumber` (inode)；损坏 `redactions.json` / `callouts.json` 写入失败戳防止 30fps 刷日志；`loadCachedChapters` 纳入 `script.json` 与 `prompter_telemetry.json` 文件戳。
9. **EditorView 播放跳短 cut 段与空格屏蔽提案抽屉**（`UI/Editor/EditorView.swift`）
   - `playShortcut` 同步屏蔽 `isProposalReviewPresented`；`runPlaybackLoop` 复用 `TimelineSegmentBuilder.nextPlayhead`。

### P3（低危与测试/可维护性）
10. **补齐测试盲区并新增回归套件**
    - 新增 `Tests/FocusCutCoreTests/ReviewFixRound2Tests.swift`（6 个纯逻辑测试）。
    - 新增 `Tests/FocusCutAppTests/ReviewFixRound2AppTests.swift`（5 个集成回归测试）。
    - 增强 `RecorderAndLibraryTests.swift`（注入真实 2s 静音、测二次运行 `cutCount`、测跨界词与尾漂移词）。
    - 增强 `TimelineAndSettingsTests.swift`（导出无字幕对照 GIF 并校验底部字幕区域像素差异）。
11. **抽取共用叠加层加载器、消除重复预览调度、直接 API 样式护栏**
    - 新增 `Render/Exporter/ExportOverlayLoader.swift`，供 `VideoExporter`、`GIFExporter`、`FrameAuditRenderer` 共用。
    - 移除 `AppBridge+Preview.swift` 与 `AppBridge+SubtitleAndAgent.swift` 在 `replaceTimelineFromDisk` 后的冗余 `schedulePreviewRender()`。
    - 抽取 `RecordingSession.resolveInitialStyle`，无 iOS 采集时强制关闭 `iosBezelEnabled`。
12. **CI 打包与 Artifact 上传**（`.github/workflows/ci.yml`）
    - 新增 `workflow_dispatch` 手动触发、将 `ReviewFixRound2AppTests` 纳入测试步骤、`find` 排除 `./build/*`。
    - 新增无签名 Release 版构建与 `FocusCut-macOS-unsigned.zip` + `.sha256` Artifact 上传（保留 14 天）。

## 本地验证结果（Linux 环境）
- 详见 PR 描述与终端输出：本 VM 为 Ubuntu 24.04（无 Swift/Xcode 工具链），无法运行 `swift build`、`swift test`、`xcodebuild` 或 `scripts/verify.sh`。
- 已完成本地静态规范检查（UI import、并发压制写法、全仓 Swift ≤ 400 行）、Skills Python 单元测试与 YAML 语法检查。
- **macOS 编译、单测与 Release 打包**由本次 PR 触发的 GitHub Actions `FocusCut macOS CI` 验证；本地安装签名版需在 Mac 拉取分支后执行 `scripts/install_local.sh`。
