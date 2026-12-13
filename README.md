<p align="center">
  <img src="Supporting/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="96" height="96" alt="FocusCut App Icon" />
</p>

<h1 align="center">FocusCut</h1>

<p align="center">
  <strong>macOS 原生多源分轨录屏 + AI 文本粗剪软件</strong><br/>
  面向技术分享者、产品演示与独立开发者 · 原始素材永不修改，所有剪辑仅落盘为 <code>timeline.json</code>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2014.0%2B-000000?logo=apple&logoColor=white" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-6.0%20Strict%20Concurrency-F05138?logo=swift&logoColor=white" alt="Swift 6.0" />
  <img src="https://img.shields.io/badge/UI-SwiftUI%20Native-0A84FF" alt="SwiftUI Native" />
  <img src="https://img.shields.io/badge/Capture-ScreenCaptureKit-34C759" alt="ScreenCaptureKit" />
</p>

---

## 界面预览

### 三栏剪辑台（实时画布 · 人像样式 · 逐字稿与时间轴）

<p align="center">
  <img src="docs/ui-refs/native-06-editor-ready.png" width="90%" alt="FocusCut Editor" />
</p>

### 菜单栏录制器 · 工程库 · 导出面板

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/ui-refs/native-01-menubar-recorder.png" alt="Menu Bar Recorder" /><br/>
      <sub><b>菜单栏多源录制器</b></sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/ui-refs/native-13-project-list.png" alt="Project Library" /><br/>
      <sub><b>本地工程库管理</b></sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/ui-refs/native-10-export-ready.png" alt="Export Panel" /><br/>
      <sub><b>VideoToolbox 硬件导出</b></sub>
    </td>
  </tr>
</table>

---

## 核心特性

| 模块 | 能力说明 |
|---|---|
| **多源分轨录制** | 基于 `ScreenCaptureKit` / `AVFoundation` / `CoreMediaIO`，Mac 屏幕、摄像头、麦克风与 iOS 设备各自独立落盘，后期可随时调整排版 |
| **录制实时预览 HUD** | 录制前与录制中支持悬浮预览画面与构图，兼顾状态栏极简控制与大界面精细调节 |
| **非破坏式剪辑** | `media/` 原始素材严格只读，所有剪辑与样式决策以“临时文件 + rename”原子写入 `timeline.json`，随时可撤销 |
| **本地人像抠图与排版** | 基于 `Vision` 本地人像分割，支持圆角/圆形/无背景人像、自定义背景壁纸与画布构图 |
| **自动缩放与混音** | 记录鼠标轨迹并聚类生成平滑自动缩放关键帧；支持音频波形显示、静音吸附与交叉淡化混音 |
| **本地转写 + AI 粗剪** | 支持 Apple 离线语音识别与本地 Whisper CLI 生成字级逐字稿，再通过大模型协议删字即剪片（API Key 仅存 macOS 钥匙串） |
| **外部素材导入** | 支持直接导入已有音视频素材建立工程，统一复用剪辑、转写与导出管线 |
| **CLI 自验证通道** | 内置 `focuscut-cli`，支持生成合成测试样本、EDL 校验与自动化回归验证 |

---

## 模块架构

```mermaid
flowchart LR
    Capture["Capture<br/>ScreenCaptureKit / AVFoundation / CGEventTap"] --> Core["FocusCutCore<br/>微秒时间 · 工程模型 · EDL 校验 · 缩放聚类"]
    AI["AI<br/>On-Device Speech / Whisper CLI / Keychain LLM"] --> Core
    Core --> Render["Render<br/>AVVideoCompositing / Vision 抠图 / VideoToolbox"]
    Core --> Bridge["AppBridge & UI<br/>纯 SwiftUI 原生界面 + 悬浮预览 HUD"]
    Render --> Bridge
    Core --> CLI["focuscut-cli<br/>合成样本与自动化验证"]
```

### 目录结构

| 目录 | 说明 |
|---|---|
| `FocusCutCore/` | 纯 Swift 逻辑（无系统框架依赖）：`Int64` 微秒时间、工程模型、EDL 校验、静音吸附、缩放聚类、快照、LLM 协议 |
| `Capture/` | `ScreenCaptureKit`、`CoreMediaIO`、`AVFoundation`、`CGEventTap`、`AVAssetWriter` 采集与分轨落盘 |
| `Render/` | `AVVideoCompositing` 合成、`Vision` 人像分割、`VideoToolbox` 硬件导出 |
| `AI/` | Apple 离线语音识别、Whisper CLI 封装、OpenAI 兼容 LLM 客户端、系统钥匙串密钥存储 |
| `AppBridge/` | App 运行时桥接：录制、实时预览 HUD、音频混音、工程库与设置管理 |
| `UI/` | 纯 macOS 原生 SwiftUI 视图与设计系统 |
| `focuscut-cli/` | 命令行入口，负责合成样本生成与流水线自检 |
| `Tests/` | `FocusCutCoreTests`、`FocusCutIntegrationTests` 与 `FocusCutAppTests` |
| `docs/` | 产品想法、架构规格、开发计划、UI 规范与踩坑清单 |
| `scripts/` | 一键验证脚本 `verify.sh` |

---

## 快速开始

### 环境要求

- **系统**：macOS 14.0+（推荐 Apple Silicon）
- **工具链**：Xcode（Swift 6.0 严格并发）、Command Line Tools
- **工程生成**：[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

### 编译与测试

工程配置统一由 [`project.yml`](project.yml) 维护，`.xcodeproj` 不入仓库：

```bash
# 1. 生成 Xcode 工程
xcodegen generate

# 2. 编译核心库与命令行工具
swift build

# 3. 运行单元测试
swift test

# 4. 编译 macOS App
xcodebuild build -scheme FocusCut

# 5. 一键全量验证
scripts/verify.sh
```

### 命令行工具

```bash
# 查看子命令
swift run focuscut-cli --help

# 生成合成测试样本
swift run focuscut-cli make-sample --out /tmp/fc-sample
```

### 本地签名说明

`project.yml` 默认使用本地自签名证书 `FocusCut Local`（关闭 App Sandbox），用于避免重复编译安装时因签名变化导致屏幕录制、摄像头、麦克风与辅助功能等 TCC 权限反复失效。首次在本地构建 App 时，可在「钥匙串访问」创建同名自签名代码签名证书，或在本地临时调整 `CODE_SIGN_IDENTITY`。

---

## 项目文档

- [AGENTS.md](AGENTS.md) — 工程约定与开发规范
- [docs/idea-brief.md](docs/idea-brief.md) — 产品构想与功能取舍
- [docs/spec.md](docs/spec.md) — 架构规格、锁定决策与数据格式
- [docs/plan.md](docs/plan.md) — 里程碑与任务拆解
- [docs/ui.md](docs/ui.md) — 界面交互与视觉规范
- [docs/pitfalls.md](docs/pitfalls.md) — 开发踩坑记录与规避方案
