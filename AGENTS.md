# AGENTS.md — FocusCut

## 项目

macOS 原生录屏 + AI 剪辑软件。给技术分享者、产品演示和独立开发者用：多源分轨录制（Mac 屏幕 / iPhone·iPad 屏幕 / 摄像头 / 麦克风各自独立保存），后期自动缩放，本地转写后用大模型做文本粗剪。原始素材永不修改，所有剪辑决策只写 `timeline.json`。

## 每次会话先读

1. 本文件
2. docs/idea-brief.md：用户确认过的想法，功能取舍以它为准
3. 当前任务卡 tasks/T-xx.md，以及卡里"先读"列出的文件
4. docs/pitfalls.md

## 常用命令

| 用途 | 命令 |
|---|---|
| 生成 Xcode 工程 | `xcodegen generate` |
| 编译 | `swift build` |
| 单元测试 | `swift test` |
| 编译 App | `xcodebuild build -scheme FocusCut` |
| 运行命令行工具 | `swift run focuscut-cli <子命令>` |
| 生成合成样本 | `swift run focuscut-cli make-sample --out /tmp/fc-sample` |
| 一键验证 | `scripts/verify.sh` |

## 目录结构

| 目录 | 放什么 |
|---|---|
| `FocusCutCore/` | 纯逻辑，不依赖系统框架：时间、模型、EDL 校验、静音吸附、缩放聚类、快照、LLM 协议 |
| `Capture/` | ScreenCaptureKit、CoreMediaIO、AVFoundation、CGEventTap、AVAssetWriter |
| `Render/` | AVVideoCompositing 合成、Vision 人像分割、VideoToolbox 导出 |
| `AI/` | WhisperKit 封装、LLM 客户端、钥匙串取 Key |
| `UI/` | SwiftUI 视图，严禁在 View 里写音视频底层逻辑 |
| `focuscut-cli/` | 命令行入口，AI 自验证的主通道 |
| `spikes/` | 技术验证用的一次性代码，不进正式 target |
| `samples/real/` | 人工录制的真实样本，不进仓库 |
| `docs/` | 规格、计划、界面规范、竞品、技术验证报告、踩坑清单 |

## 工作循环

1. 先说计划：要改哪些文件、怎么验证。涉及数据格式或模块接口时，等我确认后再动手。
2. 写代码 → 编译 → 跑任务卡里的验证命令 → 失败就自己修，直到通过。
3. 跑 `scripts/verify.sh`，确认没有改坏别的地方。
4. 写交接记录 tasks/handoff/T-xx.md；新踩的坑追加到 docs/pitfalls.md。
5. 提交到任务分支。

## 规则

- 只改任务卡"范围"内的文件。需要改范围外的文件时，在交接记录里说明原因。
- 不准编造 API。不确定某个 API 是否存在、怎么用时，先写一个最小程序编译验证，或者停下来要官方文档。
- 不准压制编译器或类型检查的报错。Swift 6 严格并发下禁止 `@unchecked Sendable` 和 `nonisolated(unsafe)`，也禁止用 `@preconcurrency` 绕过真正的并发问题。
- 不准手改 `.xcodeproj`。工程配置只改 `project.yml`，改完跑 `xcodegen generate`。
- 不准删除或跳过测试，不准放宽容差，不准只用 Mock 数据就宣布完成。涉及系统框架和真实设备的改动，必须用真实样本验证。
- 不准修改 `media/` 下的任何文件。派生数据（降噪、标准化、遮罩缓存）一律写 `derived/`。
- 不准用浮点数表示时间。时间一律 `Int64` 微秒，字段名以 `Us` 结尾。
- 常量集中放在 `AppConstants.swift`。关键路径不准静默吞掉错误，不准用 `try?` 忽略关键路径的错误，要记录结构化日志并抛出明确错误码。
- 状态用枚举或状态机表示，不准堆叠多个布尔开关。
- 单个文件不超过 400 行。
- 不准把密钥写进代码或仓库。API Key 只从系统钥匙串读取。
- docs/spec.md 第 5 节的锁定决策和第 6 节的数据格式，改动前必须先停下来请示。
- 写 JSON 一律走"临时文件 + rename"的原子写入。

## 停下来问人的情况

- 需要改锁定决策、数据格式或 idea-brief.md 的功能取舍
- 需要改 `schemaVersion` 或写迁移函数
- 同一个错误修了 3 次还没解决
- 任务卡的完成标准有歧义，或者和 spec.md 冲突
- 需要申请系统权限、安装依赖或改动签名配置

## 完成的定义

- 任务卡的完成标准逐条满足，并附上实测数值
- `scripts/verify.sh` 全部通过
- 交接记录已写，新坑已记入 pitfalls.md
