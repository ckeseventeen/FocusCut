# 第一天：从空文件夹到能跑起来

## 0. 前提

- **开发机**：Mac，macOS 14.0 及以上。当前已实测：macOS 27.2.1 / arm64 / Xcode 27.2 / Swift 6.4.2。
- **AI 工具**：Claude Code、Codex、Cursor 都可以，必须能在这台 Mac 上自己跑命令。
- **先装好**：Xcode、Command Line Tools、XcodeGen（`brew install xcodegen`）。
- **W0 人工准备**（约 2 小时）：固定一个签名身份并记下证书名；实测免费签名是否会 7 天过期、签名变化后 TCC 授权是否失效（结论写进 `docs/spikes/S0-signing.md`）；准备一台 iPhone 或 iPad 和数据线；审核 docs/spec.md 第 5、6 节。

## 1. 建仓库

```bash
mkdir FocusCut && cd FocusCut
git init
```

把本启动包的全部文件（包括 `.vibe/`）复制进来，然后提交：

```bash
git add . && git commit -m "启动文件包"
```

## 2. 第一条提示词：先对齐，不写代码

> 阅读 AGENTS.md、docs/idea-brief.md、docs/spec.md、docs/plan.md。用你自己的话复述要做什么，列出看不懂或互相矛盾的地方。不要写代码。

## 3. 第二条提示词：搭工程骨架

> 执行 tasks/T-01.md。先给出计划，我确认后再动手。

能编译、能跑 `focuscut-cli --help` 就提交一次。第一天做到这里就够了。

## 4. 第三条提示词：核心数据模型与校验器

> 执行 tasks/T-02.md。完成后运行 scripts/verify.sh，并贴出输出。

T-02 和 T-03 互不依赖，可以同时开两个会话做。

## 5. 技术验证可以并行做

T-05 到 T-09 是技术验证卡，互不依赖，产出是 `docs/spikes/` 里的报告。建议在 T-04 之后、W2 之前集中做完——这五张卡的结论会决定 W2 的设计有没有要改的地方。

其中 T-05（插 USB 线、点信任）、T-08（提供口播录音）、T-09（开辅助功能权限）需要你先做一点人工准备。

## 6. 日常循环

开新会话 → 给一张任务卡 → AI 先说计划 → 写代码、自测、自己修 → 跑 `scripts/verify.sh` → 写交接记录 → 你看结果 → 提交 → 关掉会话。

- 一个任务开一个新会话，会话拖得越长，AI 越容易糊涂。
- 同时进行的会话不要超过 2–3 个，否则你审核不过来。
- 每次改动锁定决策或数据格式前，AI 必须停下来问你。

## 7. 觉得"不是我想要的"时

不要直接让 AI 改代码。先改 docs/idea-brief.md 的功能清单，并写一条变更记录，再让 AI 按新的确认单去改。
