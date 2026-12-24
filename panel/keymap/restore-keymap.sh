#!/bin/bash
# 还原 macOS 默认键盘映射
hidutil property --set '{"UserKeyMapping":[]}'
launchctl bootout "gui/$(id -u)/local.windows-keymap" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/local.windows-keymap.plist"
echo "键盘映射已还原"
