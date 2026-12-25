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

## 3. 全自动脚本演示录屏 + 可选数字人小窗 + 一键剪辑

支持两种模式：**桌面通用模式 (`desktop`)**（操控任意 macOS 应用，支持 Vision OCR 按文字定位按钮 + 贝塞尔平滑移鼠 + 左上角急停保护）和 **无边框网页舞台模式 (`web_stage`)**（纯净 WebKit 窗口，无地址栏/隐私泄露）。

```sh
# 1) 离线校验脚本（不触碰键鼠）
focuscut-cli auto-demo --script skills/focuscut/scripts/demo_example.json --dry-run

# 2) 一键全自动：预合成旁白 → 60fps 录屏 → 精确卡点 → 自动缩放/去空档/章节条/字幕 → 导出 MP4
focuscut-cli auto-demo \
  --script demo.json \
  --out /tmp/demo.focuscut \
  --tts-cmd "python3 skills/focuscut/scripts/tts_gemini.py --text {text} --voice {voice} --language {language} --out {output}" \
  --export-mp4 /tmp/demo_1080p.mp4 \
  --export-srt /tmp/demo.srt

# 3) 可选挂载数字人小窗（直接挂本地视频，或用 --avatar-cmd 把配音 WAV 自动生成对口型 MP4 后挂入 camera 轨）
focuscut-cli auto-demo --script demo.json --out /tmp/demo.focuscut --avatar /path/to/avatar.mp4
focuscut-cli auto-demo --script demo.json --out /tmp/demo.focuscut --avatar-cmd "your-avatar-tool --audio {audio} --out {output}"

# 4) 供 AI Computer Use 实时接管的平滑桌面操控与数字人挂轨原语
focuscut-cli demo-session --action locate-ocr --ocr "导出成片"
focuscut-cli demo-session --action move-click --ocr "新建录制"
focuscut-cli demo-session --action type --text "FocusCut Demo"
focuscut-cli demo-session --action hotkey --keys cmd+k
focuscut-cli demo-session --action attach-avatar --project "$PROJ" --avatar /path/to/avatar.mp4 --shape circle --corner bottom_right
```

无边框 Web 舞台也可单独手动调试（`/open`、`/click`、`/type`、`/scroll`、`/eval`、`/quit`）：

```sh
swiftc -O skills/focuscut/scripts/record_stage.swift -o /tmp/focuscut-stage
/tmp/focuscut-stage --url https://example.com --width 1280 --height 720
```

## 4. 外部写实数字人 + 配音合轨工作流

FocusCut 不内置重型 3D/扩散数字人模型，写实数字人采用「音频驱动、轨道分离」流程：
1. 导出字幕时间轴：`focuscut-cli subtitles --project "$PROJ" --clean --srt --out /tmp/voiceover.srt`
2. 用外部 TTS 或配音工具按时间轴生成人声 WAV/MP3，再喂给外部写实数字人工具生成口播人像视频（MP4/MOV）。
3. 在 FocusCut 剪辑台右侧「工程素材」点 **「添摄像头」** 导入数字人视频、点 **「换配音」** 导入定稿人声（原素材只读保存）。
4. 开启「缩放时人像缩小避让」和「烧录成片字幕」，用 `focuscut-cli audit` 检查后导出 1080p/4K MP4。
