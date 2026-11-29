#!/bin/zsh
# Mac 版の倍速プレイヤーを作り直して /Applications に入れる。
#   ./mac/install_desktop_app.sh          作って入れ直し、開く
#   ./mac/install_desktop_app.sh --no-open 作って入れ直すだけ
set -euo pipefail
cd "$(dirname "$0")/../ios"

BUILD_DIR="${TMPDIR:-/tmp}/music3x-mac-build"
APP_NAME="倍速プレイヤー.app"
DEST="/Applications/$APP_NAME"

xcodegen generate >/dev/null
xcodebuild -project Music3x.xcodeproj -scheme Music3xMac -configuration Release \
  -destination 'platform=macOS' -derivedDataPath "$BUILD_DIR" build \
  | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true

BUILT="$BUILD_DIR/Build/Products/Release/Music3x.app"
[[ -d "$BUILT" ]] || { echo "作れませんでした"; exit 1; }

# 動いていれば閉じてから入れ替える(再生位置と印は library.json に残っている)
osascript -e 'tell application id "com.okadamasayuki.music3x.mac" to quit' >/dev/null 2>&1 || true
sleep 1
rm -rf "$DEST"
ditto "$BUILT" "$DEST"
echo "入れました: $DEST"

[[ "${1:-}" == "--no-open" ]] || open "$DEST"
