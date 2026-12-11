#!/usr/bin/env bash
# 一键验证：编译 → 单元测试 → 快照对比 → 自动测量。任意一步失败就退出。
# 每张任务卡完成时都要运行，并把输出贴进交接记录。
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

echo "==> 1/4 编译"
swift build "${SWIFT_PM_FLAGS[@]}"

echo "==> 2/4 单元测试（纯逻辑模块，应在 10 秒内完成）"
swift test "${SWIFT_PM_FLAGS[@]}"

echo "==> 2b 命令行入口自检：--help 必须列出 spec.md §7.4 的 8 个子命令"
HELP_OUTPUT="$(swift run "${SWIFT_PM_FLAGS[@]}" focuscut-cli --help)"
for cmd in inspect validate measure-sync measure-cuts transcribe rough-cut export make-sample; do
  if ! grep -q -- "$cmd" <<<"$HELP_OUTPUT"; then
    echo "FAIL: --help 缺少子命令 $cmd" >&2
    exit 1
  fi
done
echo "ok: 8 个子命令齐全"

echo "==> 3/4 快照对比"
echo "skip: 尚未建立（W2 的 T-14 之后补上）"

echo "==> 4/4 自动测量"
echo "skip: 尚未建立（T-04 之后补上）"

echo "ALL CHECKS PASSED"
