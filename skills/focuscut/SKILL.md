---
name: focuscut
description: Use FocusCut CLI to inspect, audit, edit with dual-fingerprint proposals, clean fillers/idle gaps, export subtitles/chapters/MP4, record clean web demos, and combine external digital-human portraits.
metadata:
  version: "0.1.0"
  schemaVersion: 1
---

# FocusCut Agent Skill

让 AI Agent（Claude Code / Codex / Antigravity）通过 `focuscut-cli` 安全地读、审、剪、录 `.focuscut` 工程。

## 铁律

- **绝不直接修改 `media/` 下的任何原始音视频**（D4）。
- **绝不绕过 `focuscut-cli` 直接手改 `data/timeline.json`**；所有剪辑、改字、缩放、打码都走带双指纹乐观锁的提案：`plan --validate` → `plan --submit`。
- 指纹失配（退出码 `4`）必须重新运行 `context`，禁止把新指纹硬贴到旧提案上。
- 涉及云端大模型/外部 API 时必须先告知用户；默认优先本机离线能力。
- 时间一律使用整数微秒（`*Us` 字段）或明确标注毫秒的 CLI 参数（`*-ms`）。

## 1. 标准精剪工作流

```sh
# 1) 导出只读上下文（含双指纹、语句、口头禅候选、静音、空档、点击/按键活动、打码、章节）
focuscut-cli context --project "$PROJ" --out /tmp/fc-context.json

# 2) 按需做多模态取证（只抽可疑区间，不盲剪）
focuscut-cli storyboard --project "$PROJ" --from-ms 0 --to-ms 25000 --every-ms 3000 --out /tmp/fc-sb.png
focuscut-cli frame --project "$PROJ" --source-ms 12500 --zoom-none --ocr --out /tmp/fc-frame.png
focuscut-cli cut-preview --project "$PROJ" --cut-index 0 --out /tmp/fc-seam.wav
focuscut-cli scan-pii --project "$PROJ" --every-ms 5000 --style mosaic --out /tmp/fc-pii-plan.json

# 3) 校验口头禅覆盖率与双指纹（可选审阅清单 audit.json）
python3 -B skills/focuscut/scripts/verify_plan.py \
  --context /tmp/fc-context.json --plan /tmp/fc-plan.json [--audit /tmp/fc-audit.json]

# 4) Dry-run 校验提案，再提交（需自动落盘加 --apply；仅确认后应用可不加 --apply）
focuscut-cli plan --project "$PROJ" --file /tmp/fc-plan.json --validate
focuscut-cli plan --project "$PROJ" --file /tmp/fc-plan.json --submit --apply

# 5) 体检 + 字幕 / 章节 / 成片导出
focuscut-cli audit --project "$PROJ"
focuscut-cli subtitles --project "$PROJ" --clean --srt --out /tmp/out.srt
focuscut-cli chapters --project "$PROJ" --format youtube --out /tmp/chapters.txt
focuscut-cli export --project "$PROJ" --format mp4 --preset 1080p --out /tmp/out.mp4
```

### 提案 JSON 结构

```json
{
  "schemaVersion": 1,
  "projectFingerprint": "<来自 context>",
  "contextFingerprint": "<来自 context>",
  "summary": "清理重说、口头禅并遮盖 API Key",
  "cuts": [
    {
      "fromWordIndex": 2,
      "toWordIndex": 3,
      "category": "filler",
      "reason": "明确犹豫词",
      "confidence": "high",
      "screenActionRedundant": false
    }
  ],
  "replacements": [
    {
      "wordIndex": 5,
      "expectedText": "FocusCut",
      "replacementText": "FocusCut",
      "reason": "术语规范"
    }
  ],
  "redactions": [
    {
      "id": "redact_0001",
      "sourceStartUs": 1000000,
      "sourceEndUs": 5000000,
      "x": 0.2, "y": 0.3, "width": 0.3, "height": 0.08,
      "style": "mosaic",
      "label": "API Key"
    }
  ]
}
```

风控规则：
- 单条删减超过 30 秒、`confidence != "high"` 或与鼠标点击/按键重叠（且未显式标 `screenActionRedundant: true`）时，引擎自动标记 `requiresReview: true`、`defaultChecked: false`。

## 2. 一键辅助命令

- **离线去静音**：`focuscut-cli rough-cut --project "$PROJ" --offline`
- **离线去口头禅**（保护操作重叠词）：`focuscut-cli rough-cut --project "$PROJ" --fillers`
- **无操作空档检测/裁剪**：`focuscut-cli idle --project "$PROJ" --threshold-ms 1500 --keep-ms 400 [--apply]`
- **导出 SRT**：`focuscut-cli export --project "$PROJ" --format srt --out /tmp/out.srt`

## 3. 自动演示录屏：无边框舞台 + 申报式点击

为了避免 Agent 浏览器自带的控制条/红框/气泡污染成片，网页演示优先用自带的极简无边框 `WKWebView` 舞台窗口（macOS 上用 `swiftc` 编译）：

```sh
swiftc -O skills/focuscut/scripts/record_stage.swift -o /tmp/focuscut-stage
/tmp/focuscut-stage --url https://example.com
```

启动后脚本会打印 `STAGE_READY {"port":<PORT>}`，并监听 `127.0.0.1:<PORT>`：
- `POST /open {"url": "..."}` 跳转页面
- `POST /click {"selector": "#btn"}` 读取元素中心归一化坐标并点击（返回 `{u, v}`）
- `POST /scroll {"y": 400}` 滚动页面
- `POST /eval {"js": "..."}` 执行页面 JS
- `POST /quit {}` 退出舞台

录制时每次点击把返回的 `{u, v}` 和相对录制起点的毫秒时间同步写入事件轨，并自动重算缩放：

```sh
focuscut-cli declare-click --project "$PROJ" --t-ms 4200 --x 0.62 --y 0.44 --type left_down --recluster
```

录完再执行 `focuscut-cli idle --project "$PROJ" --apply` 自动剪掉等待空档。

## 4. 外部写实数字人 + 配音合轨工作流

FocusCut 不内置重型 3D/扩散数字人模型，写实数字人采用「音频驱动、轨道分离」流程：
1. 导出字幕时间轴：`focuscut-cli subtitles --project "$PROJ" --clean --srt --out /tmp/voiceover.srt`
2. 用外部 TTS 或配音工具按时间轴生成人声 WAV/MP3，再喂给外部写实数字人工具生成口播人像视频（MP4/MOV）。
3. 在 FocusCut 剪辑台右侧「工程素材」点 **「添摄像头」** 导入数字人视频、点 **「换配音」** 导入定稿人声（原素材只读保存）。
4. 开启「缩放时人像缩小避让」和「烧录成片字幕」，用 `focuscut-cli audit` 检查后导出 1080p/4K MP4。
