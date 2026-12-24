# 键盘 Fn 键、睡眠唤醒与键盘映射

> 本页记录内建键盘 Fn 组合键的真实测试结果、睡眠相关已知现象，以及可选的 Windows 习惯键盘映射。

---

## 一、Fn 组合键逐键实测（权威结论）

> 📌 Fn 组合键实际有效。此前流传的「Fn 无效、组合键会导致整机重启」是误判：当时只测试了 Fn+F1（睡眠）并遇到睡死，没有测其它按键便以偏概全。

| 组合键 | 功能 | 结果 |
|---|---|---|
| Fn+F1 | 睡眠 | ⚠️ 有效，但有睡死通病（暂未修复，此前误判的根源） |
| Fn+F2 | 锁定 | ⚠️ 未实测 |
| Fn+F3 | 未知 | ⚠️ 未知 |
| Fn+F4 | 未知 | ⚠️ 未知 |
| Fn+F5 | 关闭触摸板 | ❌ 无效 |
| Fn+F6 | 降低键盘背光亮度 | ✅ 有效 |
| Fn+F7 | 提高键盘背光亮度 | ✅ 有效 |
| Fn+F8 | 静音 | ✅ 有效 |
| Fn+F9 | 降低音量 | ✅ 有效 |
| Fn+F10 | 提高音量 | ✅ 有效 |
| Fn+F11 | 降低亮度 | ✅ 有效 |
| Fn+F12 | 提高亮度 | ✅ 有效 |
| Sc | 屏幕反转 | ❌ 无效 |
| PrtSc | 截图 | ❌ 无效 |

### 1.1 技术背景与排障命令

- 内置键盘走 **PS/2**（`MSFT0001`，i8042），由 `VoodooPS2Controller` 的 `VoodooPS2Keyboard` 接管，其 Fn 映射表工作正常。
- `BrightnessKeys.kext` 已加载，配合 `nvrmacpibl=1` 使 Fn+F11/F12 亮度调节生效；菜单栏/系统控制中心滑块同样可用。
- 若 Fn+F11/F12 无响应而滑块可用，可检查背光是否注册：

```bash
log show --last 1m | grep -i backlight
# 期望：NVRM-xnu: backlight registered
```

---

## 二、睡眠与唤醒现状

| 场景 | 状态 | 说明 |
|---|---|---|
| 菜单 / 系统设置触发睡眠 | ⚠️ 未系统验证 | 尚未做完整多轮睡眠-唤醒回归测试 |
| Fn+F1 触发睡眠 | ⚠️ 睡死通病 | 进入睡眠后可能无法正常唤醒（黑屏卡死），暂未修复 |

- 日常需要睡眠时，优先使用苹果菜单睡眠方式，并先保存好未完成的工作。
- 不要为了「修 Fn+F1 睡死」去修改 EC query、删除 `SSDT-EC` 或一次性改动多项未验证的 ACPI/kext（后者风险极高，见 [pitfalls-and-debug.md](pitfalls-and-debug.md)）。
- `Fn+F2`（锁定）与 `Fn+F3`、`Fn+F4` 未做确认，不保证功能。

---

## 三、可选：Windows 习惯键盘映射（Ctrl 与 Command 互换）

如果你习惯 Windows 的「Ctrl + C/V」位置，可以通过 macOS 用户态的 `hidutil` 把左右 `Control` 与左右 `Command` 互换（`Option` 保持 `Option` 不变），**内置 PS/2 键盘和外接 USB/2.4G 键盘同时生效**。

脚本位于 [panel/keymap/](../panel/keymap/)：

```bash
cd panel/keymap && chmod +x enable-keymap.sh restore-keymap.sh

# 开启互换并写入登录自启 LaunchAgent（不需要 root、不需要重启）
./enable-keymap.sh

# 随时还原为 macOS 默认按键（立即生效）
./restore-keymap.sh
```

### 3.1 手动还原方法（忘记脚本位置时）

在 macOS 终端执行以下命令即可彻底还原：

```bash
hidutil property --set '{"UserKeyMapping":[]}'
launchctl bootout "gui/$(id -u)/local.windows-keymap" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/local.windows-keymap.plist"
# 验证（应输出空数组或 null）
hidutil property --get "UserKeyMapping"
```

该映射完全在用户态完成，不修改 EFI 或驱动；即使禁用驱动也不受影响。
