#!/usr/bin/env bash
# 一键验证：编译 → 单元测试 → 命令行全 8 子命令 → 合成样本与多格式导出 → media 只读 SHA-256 → App 骨架静态与截图校验。
set -euo pipefail
cd "$(dirname "$0")/.."

TMP_DIRS=()
cleanup() {
  for dir in ${TMP_DIRS[@]+"${TMP_DIRS[@]}"}; do
    rm -rf "$dir"
  done
}
trap cleanup EXIT

SWIFT_PM_FLAGS=()
if ! swift build >/dev/null 2>&1; then
  if swift build --disable-sandbox >/dev/null 2>&1; then
    echo "提示：本环境禁止嵌套沙盒，SwiftPM 已加 --disable-sandbox"
    SWIFT_PM_FLAGS=(--disable-sandbox)
  fi
fi

CLI=(swift run ${SWIFT_PM_FLAGS[@]+"${SWIFT_PM_FLAGS[@]}"} focuscut-cli)

echo "==> 1/7 编译"
swift build ${SWIFT_PM_FLAGS[@]+"${SWIFT_PM_FLAGS[@]}"}

echo "==> 2/7 单元测试（纯逻辑模块，应在 10 秒内完成）"
swift test ${SWIFT_PM_FLAGS[@]+"${SWIFT_PM_FLAGS[@]}"}

# ── V2 命令行入口（全 8 个子命令均可用） ─────────────────────────
echo "==> 3/7 命令行入口（V2）"

HELP_OUTPUT="$("${CLI[@]}" --help)"
for cmd in inspect validate measure-sync measure-cuts transcribe rough-cut export make-sample; do
  if ! grep -q -- "$cmd" <<<"$HELP_OUTPUT"; then
    echo "FAIL: --help 缺少子命令 $cmd" >&2
    exit 1
  fi
done
echo "ok: --help 列出 8 个子命令"

for cmd in inspect validate measure-sync measure-cuts transcribe rough-cut export make-sample; do
  if ! "${CLI[@]}" "$cmd" --help >/dev/null 2>&1; then
    echo "FAIL: $cmd --help 退出码非 0" >&2
    exit 1
  fi
done
echo "ok: 8 个子命令的 --help 都可用"

# 缺少 API Key 时，在线模式 rough-cut（不加 --offline）必须明确失败（不伪造成功）。
set +e
"${CLI[@]}" rough-cut --project /tmp --account __focuscut_nonexistent_test_key__ >/dev/null 2>&1
missing_key_code=$?
set -e
if [ "$missing_key_code" -eq 0 ]; then
  echo "FAIL: 缺 Key 时 rough-cut 竟然返回了 0" >&2
  exit 1
fi
echo "ok: 缺少钥匙串 Key 时在线 rough-cut 明确失败（退出码 ${missing_key_code}）"

# 参数错误必须返回 2。
set +e
"${CLI[@]}" bogus >/dev/null 2>&1; unknown_cmd_code=$?
"${CLI[@]}" validate >/dev/null 2>&1; missing_option_code=$?
set -e
if [ "$unknown_cmd_code" -ne 2 ] || [ "$missing_option_code" -ne 2 ]; then
  echo "FAIL: 参数错误应返回 2，实际是 $unknown_cmd_code / $missing_option_code" >&2
  exit 1
fi
echo "ok: 参数错误返回退出码 2"

# ── V3 合成样本与 media/ 初始 SHA-256 指纹 ────────────────────────
echo "==> 4/7 合成样本与媒体只读指纹（V3）"

SAMPLE_PARENT="$(mktemp -d)"
TMP_DIRS+=("$SAMPLE_PARENT")
SAMPLE_DIR="$SAMPLE_PARENT/fc-sample"

"${CLI[@]}" make-sample --out "$SAMPLE_DIR"
MEDIA_HASH_BEFORE="$(find "$SAMPLE_DIR/media" -type f | sort | xargs shasum -a 256)"

INSPECT_OUTPUT="$("${CLI[@]}" inspect --project "$SAMPLE_DIR")"
for expected in "t_mac" "t_ios" "t_cam" "t_mic" "state：ready" "mac_screen.wav" "mic.wav"; do
  if ! grep -q -- "$expected" <<<"$INSPECT_OUTPUT"; then
    echo "FAIL: inspect 输出缺少 '$expected'" >&2
    exit 1
  fi
done
echo "ok: inspect 读出 4 条轨道、state=ready、文件名齐全"

# ── V6 自动测量与全链路（转写 / 离线粗剪 / 多格式导出） ────────────
echo "==> 5/7 自动测量与转写/粗剪/导出管线（V6）"

"${CLI[@]}" validate --project "$SAMPLE_DIR" 2>/dev/null | python3 -m json.tool >/dev/null
echo "ok: validate 通过（退出码 0，stdout 为纯合法 JSON）"

"${CLI[@]}" measure-sync --project "$SAMPLE_DIR" 2>/dev/null | python3 -m json.tool >/dev/null
echo "ok: measure-sync 通过（各轨偏移误差 ≤ 1ms，stdout 为纯合法 JSON）"

"${CLI[@]}" measure-cuts --project "$SAMPLE_DIR" 2>/dev/null | python3 -m json.tool >/dev/null
echo "ok: measure-cuts 通过（切点峰值跳变 ≤ 3 dB，stdout 为纯合法 JSON）"

"${CLI[@]}" transcribe --project "$SAMPLE_DIR" --engine silence 2>/dev/null | python3 -m json.tool >/dev/null
echo "ok: transcribe --engine silence 通过（stdout 为纯合法 JSON）"

"${CLI[@]}" rough-cut --project "$SAMPLE_DIR" --offline 2>/dev/null | python3 -m json.tool >/dev/null
echo "ok: rough-cut --offline 通过（stdout 为纯合法 JSON）"

MP4_OUT="$SAMPLE_DIR/derived/verify_1080p.mp4"
GIF_OUT="$SAMPLE_DIR/derived/verify.gif"
XML_OUT="$SAMPLE_DIR/derived/verify.fcpxml"

"${CLI[@]}" export --project "$SAMPLE_DIR" --format mp4 --preset 1080p --out "$MP4_OUT" --measure 2>/dev/null | python3 -m json.tool >/dev/null
"${CLI[@]}" export --project "$SAMPLE_DIR" --format gif --out "$GIF_OUT" --measure 2>/dev/null | python3 -m json.tool >/dev/null
"${CLI[@]}" export --project "$SAMPLE_DIR" --format fcpxml --out "$XML_OUT" --measure 2>/dev/null | python3 -m json.tool >/dev/null

if [ ! -s "$MP4_OUT" ] || [ ! -s "$GIF_OUT" ] || [ ! -s "$XML_OUT" ]; then
  echo "FAIL: 导出产物缺失或为空" >&2
  exit 1
fi
echo "ok: MP4 / GIF / FCPXML 三格式真实导出非空且输出合法 JSON"

# 校验 MP4 同时含有视频轨和音频轨（验证音频交织分配修复生效）。
swift - "$MP4_OUT" <<'SWIFT'
import Foundation
import AVFoundation

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let asset = AVURLAsset(url: url)
let sem = DispatchSemaphore(value: 0)
var videoCount = 0
var audioCount = 0
Task {
    videoCount = (try? await asset.loadTracks(withMediaType: .video).count) ?? 0
    audioCount = (try? await asset.loadTracks(withMediaType: .audio).count) ?? 0
    sem.signal()
}
sem.wait()
guard videoCount >= 1, audioCount >= 1 else {
    fputs("FAIL: MP4 缺少音视频轨 (video=\(videoCount), audio=\(audioCount))\n", stderr)
    exit(1)
}
SWIFT
echo "ok: 导出的 MP4 同时包含视频轨和音频轨"

# 验证原始素材只读（D4 / spec §4）：全部转写、粗剪、导出后 media/ SHA-256 逐字节不变。
MEDIA_HASH_AFTER="$(find "$SAMPLE_DIR/media" -type f | sort | xargs shasum -a 256)"
if [ "$MEDIA_HASH_BEFORE" != "$MEDIA_HASH_AFTER" ]; then
  echo "FAIL: media/ 原始文件在剪辑导出过程中被改写" >&2
  exit 1
fi
echo "ok: media/ 下全部文件 SHA-256 剪辑导出前后逐字节一致"

# 验证工具自检：改坏 expected.json，measure-sync 必须报错并返回非零退出码。
python3 - "$SAMPLE_DIR/expected.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["startOffsetsUs"]["t_ios"] = 999999
json.dump(data, open(path, "w"), indent=2)
PY

set +e
"${CLI[@]}" measure-sync --project "$SAMPLE_DIR" >/dev/null 2>&1
tampered_code=$?
set -e
if [ "$tampered_code" -eq 0 ]; then
  echo "FAIL: expected.json 被改坏后 measure-sync 仍然返回 0" >&2
  exit 1
fi
echo "ok: 改坏 expected.json 后 measure-sync 返回 ${tampered_code}（工具自验证成立）"

# 故意改坏 timeline.json，validate 必须拒绝且不修改磁盘文件。
python3 - "$SAMPLE_DIR/data/timeline.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["segments"][0]["sourceEndUs"] = 99999999
json.dump(data, open(path, "w"), indent=2)
PY
BEFORE_HASH="$(shasum -a 256 "$SAMPLE_DIR/data/timeline.json" | cut -d' ' -f1)"

set +e
"${CLI[@]}" validate --project "$SAMPLE_DIR" >/dev/null 2>&1
invalid_code=$?
set -e
AFTER_HASH="$(shasum -a 256 "$SAMPLE_DIR/data/timeline.json" | cut -d' ' -f1)"

if [ "$invalid_code" -eq 0 ]; then
  echo "FAIL: 越界的 timeline.json 竟然通过了校验" >&2
  exit 1
fi
if [ "$BEFORE_HASH" != "$AFTER_HASH" ]; then
  echo "FAIL: validate 修改了磁盘上的 timeline.json" >&2
  exit 1
fi
echo "ok: 非法 EDL 被拒绝（退出码 ${invalid_code}），且磁盘文件字节未变"

# ── V5 App 骨架与静态规则 ────────────────────────────────────────
echo "==> 6/7 App 构建与静态规范检查（V5）"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "FAIL: 未安装 xcodegen（brew install xcodegen）" >&2
  exit 1
fi

APP_TMP="$(mktemp -d)"
TMP_DIRS+=("$APP_TMP")
APP_DD="$APP_TMP/dd"
XCODE_LOG="$APP_TMP/xcodebuild.log"

xcodegen generate --quiet

if ! xcodebuild build -scheme FocusCut -destination 'platform=macOS' \
      -derivedDataPath "$APP_DD" >"$XCODE_LOG" 2>&1; then
  echo "提示：本环境禁止嵌套沙盒（宏插件），xcodebuild 已加 -disable-sandbox"
  if ! xcodebuild build -scheme FocusCut -destination 'platform=macOS' \
        -derivedDataPath "$APP_DD" \
        OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' >>"$XCODE_LOG" 2>&1; then
    tail -n 40 "$XCODE_LOG" >&2
    echo "FAIL: xcodebuild build -scheme FocusCut 未通过" >&2
    exit 1
  fi
fi
echo "ok: xcodebuild build -scheme FocusCut 通过"

APP_BIN="$APP_DD/Build/Products/Debug/FocusCut.app/Contents/MacOS/FocusCut"
if [ ! -x "$APP_BIN" ]; then
  echo "FAIL: 找不到 App 可执行文件 $APP_BIN" >&2
  exit 1
fi

BANNED_IMPORTS="$(grep -rEn '^[[:space:]]*import[[:space:]]+(AVFoundation|ScreenCaptureKit|CoreMediaIO|Vision|AVFAudio|VideoToolbox)\b' UI || true)"
if [ -n "$BANNED_IMPORTS" ]; then
  echo "$BANNED_IMPORTS" >&2
  echo "FAIL: UI/ 里出现了音视频底层 import" >&2
  exit 1
fi
echo "ok: UI/ 无音视频底层 import"

CONCURRENCY_ESCAPES="$(grep -rEn '@unchecked Sendable|nonisolated\(unsafe\)|@preconcurrency' --include='*.swift' . || true)"
if [ -n "$CONCURRENCY_ESCAPES" ]; then
  echo "$CONCURRENCY_ESCAPES" >&2
  echo "FAIL: 出现了并发压制写法" >&2
  exit 1
fi
echo "ok: 全仓无并发压制写法"

LONG_FILES="$(find . -name '*.swift' -not -path './.build/*' -not -path './.git/*' -print0 \
  | xargs -0 wc -l | awk '$2 != "total" && $1 > 400 {print $1, $2}')"
if [ -n "$LONG_FILES" ]; then
  echo "$LONG_FILES" >&2
  echo "FAIL: 有 Swift 文件超过 400 行" >&2
  exit 1
fi
echo "ok: 所有 Swift 文件 ≤ 400 行"

# ── 界面截图 ──────────────────────────────────────────────────
echo "==> 7/7 界面截图渲染"

SHOT_DIR="$APP_TMP/shots"
SHOT_OUTPUT="$("$APP_BIN" --render-shots "$SHOT_DIR")"
echo "$SHOT_OUTPUT" | tail -n 1

SHOT_COUNT="$(find "$SHOT_DIR" -name '*.png' | wc -l | tr -d ' ')"
if [ "$SHOT_COUNT" -ne 14 ]; then
  echo "FAIL: 原生界面应渲染 14 张页面/状态截图，实际 $SHOT_COUNT 张" >&2
  exit 1
fi
echo "ok: 渲染出 $SHOT_COUNT 张 macOS 原生界面截图"

REPO_SHOTS="$(find docs/ui-refs -name '*.png' -exec basename {} \; | sort)"
FRESH_SHOTS="$(find "$SHOT_DIR" -name '*.png' -exec basename {} \; | sort)"
if [ "$REPO_SHOTS" != "$FRESH_SHOTS" ]; then
  diff <(echo "$REPO_SHOTS") <(echo "$FRESH_SHOTS") >&2 || true
  echo "FAIL: docs/ui-refs 与本次渲染结果不一致，请重新渲染后提交" >&2
  exit 1
fi
echo "ok: docs/ui-refs 与本次渲染的 14 张文件一一对应"

echo "ALL CHECKS PASSED"
