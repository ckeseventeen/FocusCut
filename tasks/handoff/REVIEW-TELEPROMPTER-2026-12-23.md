# 交接：提词器与新功能全量审查 + CI 修复（2026-12-23）

## 背景
审查 `origin/main` 最新两笔提交（`74556d2`、`0e2c27d`），覆盖隐身提词器、实时语音跟随、脚本对齐粗剪、Smart Framing 人像避让、响度归一化、时间轴缩放块、`TranscriptPane` 与 `install_local.sh`。同步检查了 GitHub Actions `FocusCut macOS CI`（run `51328209801`），发现 CI 在 `macos-15`（Xcode 16.4 / MacOSX15.5.sdk）编译失败。

## 做了什么
1. **修复 macOS CI 红灯（`ScreenCaptureSource.swift` + 拆分 `ScreenCaptureStreamDelegate.swift`）**：
   - 解决 `SCShareableContent` 在 `actor` 实例方法中跨隔离域发送报错（零 `@preconcurrency` / `@unchecked Sendable` / `nonisolated(unsafe)`）。
   - 将 `SCStream` 全生命周期放进 `nonisolated static startSession` 的 `Task.detached` 中，用 `OSAllocatedUnfairLock` 封装 `StopGate` 协调停止并保持单文件 ≤ 400 行。
2. **修复实时语音识别崩溃与断流（`LivePrompterSpeechEngine.swift`）**：
   - 将 `AVAudioInputNode.installTap` 与 `SFSpeechRecognizer.recognitionTask` 回调抽入顶层非 `@MainActor` `LiveSpeechBridge`，避免 CoreAudio/回调线程触发 `swift_task_checkIsolated` `SIGABRT`。
   - 增加 `isFinal`/超时自动重启续接（出错退避上限 4 次，失败后回调降级为匀速滚动）、`pause()`/`resume()` 与 `.notDetermined` 授权请求辅助方法。
3. **修复提词器累计转写误判与状态丢失（`PrompterAlignmentEngine.swift`、`TeleprompterModel.swift`、`TeleprompterHUDController.swift`、`AppBridge+Teleprompter.swift`、`AppBridge+Recording.swift`）**：
   - 新增 `processCumulativeTranscript(_:atUs:)` 与 `resetSpeechStream()`，按未消费尾窗匹配，修复旧句锚点持续命中导致永远不进入「自由发挥悬停」的问题。
   - 切换模式时不再重建 `alignmentEngine` 丢失遥测；手动上/下一句与暂停使用录制真实时间戳。
   - `TeleprompterHUDController.show()` 不再重复替换 `contentView` 或重置用户拖拽位置。
   - 录制暂停/恢复/启动失败同步联动提词器驱动。
4. **修复 Smart Framing 锚点方向反向（`ZoomClusterer.swift`）**：
   - 按 `p' = s * p - (s - 1) * T` 反解锚点 `T = (s * p - desired) / (s - 1)`，水平边距与 `FrameCanvasRenderer` 对齐（`0.055 * 9/16`），确保实际渲染点离开人像遮挡区。
5. **修复术语分类误伤与空操作撤销记录（`ScriptDocument.swift`、`ScriptAlignedRoughCut.swift`、`RoughCutService+ScriptAligned.swift`、`AppBridge+Preview.swift`）**：
   - 纯数字（如 `2026`）与普通句首大写词（如 `Today`）不再标记为技术术语；短词（< 6 字符）只做大小写精确归一化（如 `mp4` → `MP4`），避免误改 `list`/`last`。
   - 脚本粗剪未修改时间线/文稿时不提交快照或重写磁盘，避免 `FileNotFound` 与幽灵撤销项。
6. **UI 与性能/安装脚本优化**：
   - `TimelineBar.swift`：按 `sourceStartUs` 排序并限制缩放块视觉宽度不超越下一个缩放块或右边界。
   - `TranscriptPane.swift`：顶栏拆为标题行 + 紧凑操作行，防止 280pt 窄栏挤压按钮文案。
   - `AudioLoudnessNormalizer.swift`：单次遍历同时统计输出积分 LUFS，减少一半 PCM 内存扫描。
   - `scripts/install_local.sh`：先跑 `scripts/verify.sh`（可传 `--skip-verify`）再安全退出并覆盖安装 `/Applications/FocusCut.app`。
7. **测试与文档**：
   - 更新 `smartFramingAvoidsPortraitCorner` 校验实际渲染映射点，新增 `technicalTermClassificationAndShortWordSafety` 与 `cumulativeTranscriptHoldReentryAndReset`。
   - 新踩坑已追加到 `docs/pitfalls.md`。

## 验证结果
- 本地静态检查（Linux VM，无 macOS/Swift 工具链）：所有 `.swift` ≤ 400 行、UI 零底层音视频 import、全仓零并发压制写法、`git diff --check` 与 `bash -n scripts/install_local.sh` 通过。
- 远端 macOS 验证：见提交后 GitHub Actions `FocusCut macOS CI` 运行结果（推送后更新或查看 Actions 页面）。

## 范围说明
- `Capture/ScreenCapture/ScreenCaptureSource.swift`（及拆出的 `ScreenCaptureStreamDelegate.swift`）为修复 CI 必改文件。
- 未改动 `schemaVersion`、`docs/spec.md` 第 5 节锁定决策或第 6 节数据格式。
