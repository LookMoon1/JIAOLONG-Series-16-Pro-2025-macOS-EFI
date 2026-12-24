# 使用风险、排错方法与救援回滚

> 本页汇总改配置、系统更新、排查启动问题以及驱动异常时的处理步骤。
> 涉及 `config.plist` 的修改请同时遵守仓库 [AGENTS.md](../AGENTS.md) 中的 R1–R10 红线。

---

## 一、系统更新与 Wi-Fi 风险（高风险提示）

Wi-Fi 依赖 `-yyavicnoverify`（红线 R6）：YYavicWiFi 0.8.0 的原生层针对 macOS 26.7.2（`25G332`）编译，本机系统是 `26.7.3 (25G342)`，二者 IO80211/Skywalk 布局目前一致，所以跳过 build 检查可以工作。

- 风险：升级到其它 build（如 26.8）后布局一旦变化，**可能导致 kernel panic**。
- 规则：不要为了「顺手干净」删掉 `-yyavicnoverify`（删了 Wi-Fi 就没了）；**升级 macOS 前必须先备份 EFI**，并确认有对应新 build 的驱动。

---

## 二、改了配置却不生效：两个高频原因

### 2.1 改错了 EFI（U 盘 vs 内置盘）

本机有**两份 EFI**（内置盘 ESP 与 U 盘 `EFI`），改配置时两份都要同步。

- 判断当前从哪份引导：看 OpenCore 日志 `opencore-*.txt` 写在哪个分区根目录（**文件名是 UTC 时间，比北京时间早 8 小时**）。
- 若开机能进桌面但驱动版本没变，先确认是不是从另一份未同步的 EFI 引导了系统。

### 2.2 boot-args 覆盖 NVRAM 同名变量

- `boot-args` 里的 `revpatch` 会覆盖 NVRAM 中的 `revpatch`，只写 `revpatch=sbvmm` 会导致 `cpuname` 失效，CPU 名称显示回 `16-Core Intel Xeon W`。
- 正解是合并写成 `revpatch=sbvmm,cpuname`（仓库默认配置已包含）。
- 另外注意 `NVRAM → Delete` 中必须保留 `boot-args`，否则主板 NVRAM 里的旧参数可能阻止新参数覆盖。

### 2.3 绝对不要用 PowerShell `[xml]` 改布尔节点（R11）

PowerShell 的 `[xml]` 对象会把 `<true/>` 保存为非法的 `<true>false</true>`，OpenCore 直接解析失败、无法启动。

正确做法：用**文本编辑器替换原文**，或用 Python `plistlib`（确保输出 XML、无 BOM、LF 行尾），改完执行：

```bash
python3 scripts/validate.py EFI/OC/config.plist
plutil -lint EFI/OC/config.plist   # macOS 下执行
```

---

## 三、静默启动下的日志排查

日常已关闭 `-v` 刷屏，`Misc → Debug → Target=0x40`（只写文件）。

### 3.1 临时开启详细日志

1. 在 `boot-args` 临时加回 `-v`。
2. 把 `Misc → Debug → Target` 从 `0x40` 改为 `0x43`，`AppleDebug` 改为 `True`。
3. **排查完立刻改回去**，否则每次开机都会刷屏。

### 3.2 日志文件位置与清理

日志在引导所用 EFI 分区根目录 `opencore-YYYY-MM-DD-HHMMSS.txt`（UTC 时间命名）。

```bash
# macOS 下清理旧日志，只保留最近 5 份（挂载路径按实际替换）
cd /Volumes/EFI
ls -t opencore-*.txt | tail -n +6 | xargs rm -f
```

---

## 四、自研驱动与控制中心的使用注意

1. 热加载不可用：`kmutil load` / `kmutil load -z` 在本机会返回 `requires a reboot`（exit 28）或 `not approved to load`（exit 27）。更新 `MechrevoEC.kext` 后必须放入 EFI 并**重启**生效。
2. 权限要求：macOS 下放入 EFI 的 kext 权限需为 `root:wheel`、目录与文件 `755`。
3. 检查驱动加载：运行 `ioreg -c MechrevoEC -r -d 1`，确认 `DriverVersion = 11`、`ProbeOK = Yes`、`Failures = 0`。若显示 `9`，说明加载的是旧驱动。
4. App 连接判定：控制中心只有在 UserClient `getVersion >= 11` 成功后才开放控制按钮，只读 v9 驱动下不会误开放。
5. `mecctl` 短连接自动兜底：`mecctl boost 1` 或 `mecctl mode ...` 执行完会立即关闭 UserClient 连接，触发驱动自动恢复本连接接管的强冷状态——风扇很快回落是设计好的安全行为。需要持续保持强冷请用 GUI 控制中心（保持窗口开启）。

---

## 五、🔴 严禁启用 `SSDT-MechrevoData.aml`（R10）

2026-11-19 曾因同时启用自定义 SSDT `SSDT-MechrevoData.aml` 与改版驱动 v7 导致 **macOS 完全无法启动**（元凶未定位）。

当前稳定组合是：`MechrevoEC` v11 驱动启用 + `SSDT-MechrevoData.aml` 保持 `Enabled=False`。v11 完全不需要该 SSDT。

---

## 六、开不了机怎么救援（Windows 下修复）

### 6.1 禁用单个有问题的 kext

1. 开机进 Windows，用管理员 PowerShell 执行：

```powershell
mountvol S: /S
```

2. 用**文本编辑器**（不要用 PowerShell `[xml]`）打开 `S:\EFI\OC\config.plist`。
3. 找到 `MechrevoEC.kext`（或其它刚改动的 kext）条目，把对应的 `<key>Enabled</key><true/>` 改为 `<false/>`，保存后重启。

### 6.2 恢复备份的配置文件

| 备份来源 | 适用场景 |
|---|---|
| U 盘 `F:\EFI\OC\config.plist.backup-pre-sync-20261224-210255` | 回退 12-24 CPU 名称参数改动前的 U 盘配置 |
| U 盘 `F:\EFI\OC\config.plist.backup-pre-quietboot-20261118-100035` | 回退静默启动之前的配置（会重新出现开机刷屏） |
| EFI 内 `config.plist.bak-win-20261119-032312` | 11-19 事故的原始干净配置备份 |
| U 盘 `F:\内置EFI备份-20261222\EFI备份_2026-12-22.zip` | 12-22 内置盘整个 ESP 的完整快照（用于整体还原内置 EFI） |

---

## 七、回滚到旧版只读 v9 驱动

如果不需要软件切档与强冷，想退回最保守的只读版本：

1. 用 `MechrevoEC-v9.kext`（本机 `EFI/OC/Kexts-backup-v9/` 或 `EFI-分发包/backups/` 内有备份）覆盖 `EFI/OC/Kexts/MechrevoEC.kext`，`config.plist` 不需要改，重启即可。
2. 删除 `/Applications/机械革命控制中心.app`（v11 专用 App 不要配 v9 驱动使用）。
3. 旧只读面板与 v9 驱动源码位于仓库 [panel/legacy-readonly/](../panel/legacy-readonly/)，桌面组件 [panel/widget/](../panel/widget/) 两种驱动都能读。
