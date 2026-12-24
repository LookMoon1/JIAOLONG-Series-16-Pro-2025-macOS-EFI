#!/bin/bash
# 开启 Windows 习惯键盘映射（Ctrl <-> Command 互换，所有键盘生效并开机自启）
set -e
JSON='{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":30064771296,"HIDKeyboardModifierMappingDst":30064771299},{"HIDKeyboardModifierMappingSrc":30064771299,"HIDKeyboardModifierMappingDst":30064771296},{"HIDKeyboardModifierMappingSrc":30064771300,"HIDKeyboardModifierMappingDst":30064771303},{"HIDKeyboardModifierMappingSrc":30064771303,"HIDKeyboardModifierMappingDst":30064771300}]}'
hidutil property --set "$JSON"
mkdir -p "$HOME/Library/LaunchAgents"
cp "$(dirname "$0")/local.windows-keymap.plist" "$HOME/Library/LaunchAgents/local.windows-keymap.plist"
launchctl bootout "gui/$(id -u)/local.windows-keymap" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/local.windows-keymap.plist"
echo "键盘映射已开启"
