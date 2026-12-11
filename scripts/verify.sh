#!/usr/bin/env bash
# 一键验证：编译 → 单元测试 → 快照对比 → 自动测量。任意一步失败就退出。
# 每张任务卡完成时都要运行，并把输出贴进交接记录。
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> 1/4 编译"
swift build

echo "==> 2/4 单元测试（纯逻辑模块，应在 10 秒内完成）"
swift test

echo "==> 3/4 快照对比"
echo "skip: 尚未建立（W2 的 T-14 之后补上）"

echo "==> 4/4 自动测量"
if swift run focuscut-cli --help >/dev/null 2>&1; then
  SAMPLE_DIR="$(mktemp -d)/fc-sample"
  swift run focuscut-cli make-sample --out "$SAMPLE_DIR"
  swift run focuscut-cli validate --project "$SAMPLE_DIR"
  swift run focuscut-cli measure-sync --project "$SAMPLE_DIR"
else
  echo "skip: focuscut-cli 尚未建立（T-04 之后补上）"
fi

echo "ALL CHECKS PASSED"
