#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then
  echo "TopTask 是原生 macOS 应用；请在 Mac 上执行本脚本。" >&2
  exit 1
fi
command -v swift >/dev/null || { echo "请先安装 Xcode Command Line Tools。" >&2; exit 1; }
swift test
swift build -c release --product TopTask
BIN="$(swift build -c release --show-bin-path)/TopTask"
DEST="$PWD/dist/TopTask.app"
STAGE="$(mktemp -d "$PWD/.TopTask-stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/TopTask.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/TopTask"
cat >"$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
<key>CFBundleExecutable</key><string>TopTask</string>
<key>CFBundleIdentifier</key><string>com.toptask.desktop</string>
<key>CFBundleName</key><string>TopTask</string>
<key>CFBundleDisplayName</key><string>TopTask</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.3</string>
<key>CFBundleVersion</key><string>4</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
mkdir -p "$PWD/dist"
# Do not overwrite an existing app until the candidate has built and signed.
if [[ -e "$DEST" ]]; then
  mv "$DEST" "$PWD/dist/TopTask.previous.$(date +%Y%m%d%H%M%S).app"
fi
mv "$APP" "$DEST"
echo "已生成：$DEST"
