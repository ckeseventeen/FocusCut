#!/usr/bin/env bash
# 本地编译打包 FocusCut.app、执行验证，再安全覆盖安装到 /Applications/FocusCut.app。
# 支持可选参数：--skip-verify（跳过 verify.sh，仅用于快速本地调试）。
set -euo pipefail
cd "$(dirname "$0")/.."

SKIP_VERIFY=0
for arg in "$@"; do
  case "$arg" in
    --skip-verify) SKIP_VERIFY=1 ;;
    *)
      echo "未知参数：$arg（支持：--skip-verify）" >&2
      exit 2
      ;;
  esac
done

# 自动检测完整版 Xcode（避免 xcode-select 指向 CommandLineTools 时 xcodebuild 报错）
if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if ! xcodebuild -version >/dev/null 2>&1; then
  echo "错误：未检测到完整版 Xcode（当前 xcode-select 指向 $(xcode-select -p 2>/dev/null || echo 未知)）。" >&2
  echo "请先安装 Xcode，或执行：sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
  exit 1
fi

echo "==> 1/5 生成 Xcode 工程"
xcodegen generate --quiet

SIGN_ARGS=()
if ! security find-identity -v -p codesigning 2>/dev/null | grep -q "FocusCut Local"; then
  echo "提示：钥匙串中未找到 'FocusCut Local' 证书，临时改用本地 ad-hoc 签名 (-)"
  SIGN_ARGS=(CODE_SIGN_IDENTITY="-")
fi

BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

echo "==> 2/5 编译 Release 版 FocusCut.app"
xcodebuild build \
  -scheme FocusCut \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$BUILD_DIR/dd" \
  "${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"}"

APP_BUILT="$BUILD_DIR/dd/Build/Products/Release/FocusCut.app"
if [ ! -d "$APP_BUILT" ]; then
  echo "错误：未找到编译产物 $APP_BUILT" >&2
  exit 1
fi

if [ "$SKIP_VERIFY" -eq 0 ]; then
  echo "==> 3/5 运行全量功能验证 (scripts/verify.sh)"
  bash scripts/verify.sh
else
  echo "==> 3/5 已跳过全量验证 (--skip-verify)"
fi

echo "==> 4/5 编译并安装 Release 版 focuscut-cli"
swift build -c release --product focuscut-cli
CLI_BUILT=".build/release/focuscut-cli"
if [ -x "$CLI_BUILT" ]; then
  mkdir -p "$HOME/.local/bin"
  install -m 755 "$CLI_BUILT" "$HOME/.local/bin/focuscut-cli"
  echo "已安装 CLI：$HOME/.local/bin/focuscut-cli"
fi

echo "==> 5/5 安全退出旧版并覆盖安装到 /Applications/FocusCut.app"
osascript -e 'quit app "FocusCut"' >/dev/null 2>&1 || true
sleep 1
killall FocusCut 2>/dev/null || true
rm -rf /Applications/FocusCut.app
ditto "$APP_BUILT" /Applications/FocusCut.app
echo "已覆盖安装：/Applications/FocusCut.app"

echo "==> 启动 FocusCut.app"
open /Applications/FocusCut.app
