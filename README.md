# FocusCut

macOS 原生多源分轨录屏 + AI 文本粗剪软件，面向技术分享者、产品演示与独立开发者。

> 原始素材永不修改，所有剪辑决策以原子写入的方式保存在 `timeline.json` 中；支持多轨独立录制、实时悬浮预览、智能人像抠图、本地离线转写与基于大模型的文本粗剪。

## 核心能力

- **多源分轨录制**：基于 ScreenCaptureKit / AVFoundation / CoreMediaIO，Mac 屏幕、摄像头、麦克风（及 iOS 设备采集）各自独立落盘，互不破坏。
- **录制实时预览 HUD**：录制前与录制中可悬浮预览画面与构图，支持大界面录制面板与状态栏快速控制。
- **外部素材导入与工程库**：支持直接导入外部音视频素材创建工程，统一在本地工程库中管理。
- **人像抠图与样式编排**：基于 Vision 的本地人像分割，支持圆角/圆形/无背景等多种人像样式、背景壁纸与画布排版自定义。
- **自动缩放与时间轴**：记录鼠标事件轨迹并聚类生成平滑自动缩放关键帧；支持音频波形显示、无损剪辑与交叉淡化混音。
- **本地离线转写 + AI 文本粗剪**：支持 Apple 原生离线语音识别（On-Device Speech）与本地 Whisper CLI 生成字级逐字稿，再通过大模型协议做文本删改驱动视频粗剪（API Key 仅存系统钥匙串，不落代码）。
- **命令行自验证通道（`focuscut-cli`）**：支持生成合成样本、校验 EDL、执行核心渲染与验证脚本。

## 目录结构

| 目录 | 说明 |
|---|---|
| `FocusCutCore/` | 纯 Swift 逻辑（不依赖系统框架）：`Int64` 微秒时间、工程模型、EDL 校验、静音吸附、缩放聚类、快照、LLM 协议 |
| `Capture/` | ScreenCaptureKit、CoreMediaIO、AVFoundation、CGEventTap、AVAssetWriter 采集与落盘 |
| `Render/` | `AVVideoCompositing` 画布合成、Vision 人像分割、VideoToolbox 导出 |
| `AI/` | Apple 离线语音识别、Whisper CLI 封装、LLM 客户端、钥匙串密钥管理 |
| `AppBridge/` | App 运行时桥接、录制/预览/混音/工程库与悬浮 HUD 控制 |
| `UI/` | 纯 macOS 原生 SwiftUI 视图与设计系统 |
| `focuscut-cli/` | 命令行入口，用于合成样本生成与自动化验证 |
| `Tests/` | 核心单元测试（`FocusCutCoreTests`）、集成测试与 App 测试（`FocusCutAppTests`） |
| `docs/` | 产品想法、规格说明、开发计划、UI 规范与踩坑记录 |
| `scripts/` | 一键验证脚本 `verify.sh` |

## 环境要求

- **系统**：macOS 14.0+（Apple Silicon 推荐）
- **工具链**：Xcode（Swift 6.0 严格并发模式）、Command Line Tools
- **工程生成**：[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

## 快速开始

### 1. 生成 Xcode 工程

工程配置统一维护在 [`project.yml`](project.yml)，`.xcodeproj` 不入仓库：

```bash
xcodegen generate
```

### 2. 编译与测试

```bash
# SwiftPM 编译核心库与 CLI
swift build

# 运行单元测试
swift test

# 编译 macOS App
xcodebuild build -scheme FocusCut

# 一键全量验证
scripts/verify.sh
```

### 3. 使用命令行工具

```bash
# 查看可用子命令
swift run focuscut-cli --help

# 生成合成测试样本
swift run focuscut-cli make-sample --out /tmp/fc-sample
```

### 4. 本地签名说明

`project.yml` 默认使用本地自签名证书 `FocusCut Local`（关闭 App Sandbox），用于避免重复编译安装时因签名漂移导致屏幕录制/麦克风/摄像头/辅助功能等 TCC 权限反复失效。首次在本地构建 App 时，可在「钥匙串访问」创建一个名为 `FocusCut Local` 的自签名代码签名证书，或在本地临时调整 `CODE_SIGN_IDENTITY`。

## 项目文档

- [AGENTS.md](AGENTS.md) — 工程约定与开发规范
- [docs/idea-brief.md](docs/idea-brief.md) — 产品构想与功能取舍
- [docs/spec.md](docs/spec.md) — 架构规格、锁定决策与数据格式
- [docs/plan.md](docs/plan.md) — 里程碑与任务拆解
- [docs/ui.md](docs/ui.md) — 界面交互与视觉规范
- [docs/pitfalls.md](docs/pitfalls.md) — 踩坑记录与规避方案
