#!/bin/zsh
set -e

ROOT="${0:A:h}"
APP="$ROOT/Pulse.app"

swift build -c release --disable-sandbox --package-path "$ROOT"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/.build/release/Pulse" "$APP/Contents/MacOS/Pulse"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
# SwiftPM 资源包（品牌图标）随 app 一起分发
if [[ -d "$ROOT/.build/release/Pulse_Pulse.bundle" ]]; then
    cp -R "$ROOT/.build/release/Pulse_Pulse.bundle" "$APP/Contents/Resources/"
fi
touch "$APP"

echo "已生成：$APP"
