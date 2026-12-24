#!/bin/bash
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"
APP="机械革命控制中心.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -module-cache-path "$HERE/.module-cache" \
  -o "$APP/Contents/MacOS/MechrevoControl" main.swift -framework Cocoa -framework IOKit -framework SwiftUI
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - --identifier com.local.MechrevoControl "$APP" >/dev/null 2>&1 || true
echo "构建完成: $(pwd)/$APP"
