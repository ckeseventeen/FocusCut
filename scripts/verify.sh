#!/usr/bin/env bash
# 一键验证：编译 → 单元测试 → 命令行入口 → 合成样本 → 自动测量 → App 骨架 → 界面截图。
# 任意一步失败就退出。每张任务卡完成时都要运行，并把输出贴进交接记录。
set -euo pipefail
cd "$(dirname "$0")/.."

# SwiftPM 编译清单时要调 sandbox-exec。在受限环境（agent 沙盒、某些 CI）里系统会拒绝嵌套沙盒，
# 报 `sandbox_apply: Operation not permitted`。先探测一次，被拒就加 --disable-sandbox。
SWIFT_PM_FLAGS=()
if ! swift build >/dev/null 2>&1; then
  if swift build --disable-sandbox >/dev/null 2>&1; then
    echo "提示：本环境禁止嵌套沙盒，SwiftPM 已加 --disable-sandbox"
    SWIFT_PM_FLAGS=(--disable-sandbox)
  fi
fi

CLI=(swift run "${SWIFT_PM_FLAGS[@]}" focuscut-cli)

echo "==> 1/7 编译"
swift build "${SWIFT_PM_FLAGS[@]}"

echo "==> 2/7 单元测试（纯逻辑模块，应在 10 秒内完成）"
swift test "${SWIFT_PM_FLAGS[@]}"

# ── V2 命令行入口 ──────────────────────────────────────────────
echo "==> 3/7 命令行入口（V2）"

HELP_OUTPUT="$("${CLI[@]}" --help)"
for cmd in inspect validate measure-sync measure-cuts transcribe rough-cut export make-sample; do
  if ! grep -q -- "$cmd" <<<"$HELP_OUTPUT"; then
    echo "FAIL: --help 缺少子命令 $cmd" >&2
    exit 1
  fi
done
echo "ok: --help 列出 8 个子命令"

# 每个子命令的 --help 必须说明用途和参数，且退出码为 0。
for cmd in inspect validate measure-sync measure-cuts transcribe rough-cut export make-sample; do
  if ! "${CLI[@]}" "$cmd" --help >/dev/null 2>&1; then
    echo "FAIL: $cmd --help 退出码非 0" >&2
    exit 1
  fi
done
echo "ok: 8 个子命令的 --help 都可用"

# 未实现的子命令必须返回非零退出码，不假装成功。
for cmd in transcribe rough-cut export; do
  set +e
  "${CLI[@]}" "$cmd" --project /tmp >/dev/null 2>&1
  code=$?
  set -e
  if [ "$code" -eq 0 ]; then
    echo "FAIL: 未实现的子命令 $cmd 返回了 0" >&2
    exit 1
  fi
done
echo "ok: 未实现的子命令返回非零退出码"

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

# ── V3 合成样本 ────────────────────────────────────────────────
echo "==> 4/7 合成样本（V3）"

SAMPLE_DIR="$(mktemp -d)/fc-sample"
trap 'rm -rf "$(dirname "$SAMPLE_DIR")"' EXIT

"${CLI[@]}" make-sample --out "$SAMPLE_DIR"

INSPECT_OUTPUT="$("${CLI[@]}" inspect --project "$SAMPLE_DIR")"
for expected in "t_mac" "t_ios" "t_cam" "t_mic" "state：ready" "mac_screen.wav" "mic.wav"; do
  if ! grep -q -- "$expected" <<<"$INSPECT_OUTPUT"; then
    echo "FAIL: inspect 输出缺少 '$expected'" >&2
    exit 1
  fi
done
echo "ok: inspect 读出 4 条轨道、state=ready、文件名齐全"

# ── V6 自动测量 ────────────────────────────────────────────────
echo "==> 5/7 自动测量（V6）"

"${CLI[@]}" validate --project "$SAMPLE_DIR"
echo "ok: validate 通过（退出码 0）"

"${CLI[@]}" measure-sync --project "$SAMPLE_DIR" >/dev/null
echo "ok: measure-sync 通过（各轨偏移误差 ≤ 1ms）"

"${CLI[@]}" measure-cuts --project "$SAMPLE_DIR" >/dev/null
echo "ok: measure-cuts 通过（切点峰值跳变 ≤ 3 dB）"

# 验证工具本身也要验证：故意改坏 expected.json，measure-sync 必须报错并返回非零退出码。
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
  echo "FAIL: expected.json 被改坏后 measure-sync 仍然返回 0——验证工具自己没被验证" >&2
  exit 1
fi
echo "ok: 改坏 expected.json 后 measure-sync 返回 ${tampered_code}（工具自验证成立）"

# 故意改坏 timeline.json，validate 必须拒绝且不修改磁盘文件。
python3 - "$SAMPLE_DIR/data/timeline.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["segments"][1]["sourceEndUs"] = 99999999   # 越界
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

# ── V5 App 骨架 ───────────────────────────────────────────────
echo "==> 6/7 App 骨架编译与静态检查（V5）"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "FAIL: 未安装 xcodegen（brew install xcodegen）" >&2
  exit 1
fi

APP_TMP="$(mktemp -d)"
trap 'rm -rf "$APP_TMP"' EXIT
APP_DD="$APP_TMP/dd"
XCODE_LOG="$APP_TMP/xcodebuild.log"

xcodegen generate --quiet

# xcodebuild 编译 SwiftUI 宏时要给宏插件套沙盒；受限环境禁止嵌套沙盒，
# 报 `external macro implementation type 'SwiftUIMacros.StateMacro' could not be found`。
# 先按原样试一次，失败再加 -disable-sandbox 重试。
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

# 界面层不许碰音视频底层：采集/渲染/转写由 Capture / Render / AI 三个模块负责。
BANNED_IMPORTS="$(grep -rEn '^[[:space:]]*import[[:space:]]+(AVFoundation|ScreenCaptureKit|CoreMediaIO|Vision|AVFAudio|VideoToolbox)\b' UI || true)"
if [ -n "$BANNED_IMPORTS" ]; then
  echo "$BANNED_IMPORTS" >&2
  echo "FAIL: UI/ 里出现了音视频底层 import" >&2
  exit 1
fi
echo "ok: UI/ 无音视频底层 import"

# 并发压制手段全仓禁用（AGENTS.md：Swift 6 严格并发，不许绕过）。
CONCURRENCY_ESCAPES="$(grep -rEn '@unchecked Sendable|nonisolated\(unsafe\)|@preconcurrency' --include='*.swift' . || true)"
if [ -n "$CONCURRENCY_ESCAPES" ]; then
  echo "$CONCURRENCY_ESCAPES" >&2
  echo "FAIL: 出现了并发压制写法" >&2
  exit 1
fi
echo "ok: 全仓无 @unchecked Sendable / nonisolated(unsafe) / @preconcurrency"

# 单文件不超过 400 行（AGENTS.md）。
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
if [ "$SHOT_COUNT" -ne 42 ]; then
  echo "FAIL: 应渲染 42 张（3 方案 × 14 张），实际 $SHOT_COUNT 张" >&2
  exit 1
fi
echo "ok: 渲染出 $SHOT_COUNT 张截图"

# 仓库里的截图必须和这次渲染出来的同名同数量——否则说明 docs/ui-refs 过期了。
REPO_SHOTS="$(find docs/ui-refs -name '*.png' -exec basename {} \; | sort)"
FRESH_SHOTS="$(find "$SHOT_DIR" -name '*.png' -exec basename {} \; | sort)"
if [ "$REPO_SHOTS" != "$FRESH_SHOTS" ]; then
  diff <(echo "$REPO_SHOTS") <(echo "$FRESH_SHOTS") >&2 || true
  echo "FAIL: docs/ui-refs 与本次渲染结果不一致，请重新渲染后提交" >&2
  exit 1
fi
echo "ok: docs/ui-refs 与本次渲染的 42 张文件一一对应"

echo "ALL CHECKS PASSED"
