# 机械革命蛟龙 16 Pro · macOS 控制中心（EC 驱动 v11）

> 适配环境：macOS 26.7.3（25G342）、AMD Ryzen 9 9955HX + RTX 5060 Laptop、EC ProjectId `0x1A`。
> 由早期的只读性能面板（v9）升级为 **EC 传感器读取 + 白名单受控写入** 的原生控制中心。

## 本篇内容

- [一、当前能力总览](#一当前能力总览)
- [二、目录结构](#二目录结构)
- [三、工作原理](#三工作原理)
- [四、编译](#四编译)
- [五、部署与验证](#五部署与验证)
- [六、已实测的寄存器语义](#六已实测的寄存器语义)
- [七、固件边界与已证伪项](#七固件边界与已证伪项)
- [八、踩坑与安全红线](#八踩坑与安全红线)
- [九、回滚](#九回滚)
- [十、参考与致谢](#十参考与致谢)

---

## 一、当前能力总览

| 功能 | 状态 | 说明 |
|---|---|---|
| 风扇真实转速（RPM） | ✅ | CPU 读 `0x464/0x465`，GPU 读 `0x46C/0x46D`（16 位大端） |
| 风扇实时占空比 | ✅ | 读 `0x75B` / `0x75C`（范围 0–200，除以 2 为百分比） |
| CPU / GPU 温度 | ✅ | 读 `0x449` / `0x44F`（CPU 满载实测 65 → 87℃ 并随负载回落） |
| 性能模式切换 | ✅ | 软件切办公 / 均衡 / 狂暴（写 `0x727` + `0x751`），不影响机身物理性能键 |
| 一键强冷 / 退出强冷 | ✅ | 置位或清除 `0x767` bit2（强冷状态以 `0x768` bit2 或 `0x751` bit6 回读确认） |
| 恢复自动与退出兜底 | ✅ | 一键恢复 EC 自动调速；最后一个 UserClient 断开或驱动 `stop()` 时自动交还控制权 |
| 任意百分比锁风扇转速 | ❌ | 本机 EC 固件（ProjectId `0x1A`）不采纳 RAM Fan 1.5 表与裸窗口 PWM 写入，App 已移除该控件 |
| 读 EC 实存（自定义 SSDT） | ❌ | 不需要，且红线 R10 禁止启用 `SSDT-MechrevoData.aml` |

控制中心界面（`app/main.swift`）为 SwiftUI 深色玻璃风：双环形 PWM 仪表（中心大字 RPM）、温度胶囊、
三档性能模式卡片、一键强冷开关，以及「退出 App 时恢复自动」开关（默认开启）。

> 📌 关于物理性能键：本方案**不写 `0x741` 控制台在线位**，切档直接写 `0x727=0x00` 与 `0x751`（办公 `0xA0`、均衡 `0x00`、狂暴 `0x10`），因此机身独立性能键仍可正常循环切档。

---

## 二、目录结构

```text
panel/
├── kext/                        v11 驱动源码（IOService + IOUserClient 白名单接口）
│   ├── MechrevoEC.cpp
│   ├── Info.plist               CFBundleVersion = 11 / CFBundleShortVersionString = 1.11
│   └── build.sh
├── app/                         控制中心 App（SwiftUI 美化版）
│   ├── main.swift
│   ├── Info.plist               Bundle ID: com.local.MechrevoControl
│   ├── build.sh
│   └── classic/                 旧版 AppKit 朴素界面备份（源码相同功能，仅界面不同）
├── cli/                         命令行调试与集成测试工具
│   ├── mecctl.swift             status / mode / boost / restore / read
│   ├── integration_test.c       长连接集成测试（默认不跑固件不支持的固定 PWM）
│   ├── test_conn.c              UserClient 连通性与参数计数测试
│   └── build.sh
├── keymap/                      Windows 习惯键盘映射（用户态 hidutil，无需 root）
│   ├── enable-keymap.sh
│   ├── restore-keymap.sh
│   └── local.windows-keymap.plist
├── widget/                      桌面悬浮组件（同时兼容 v11 离散属性与 v9 MidMap）
│   ├── main.swift
│   ├── Info.plist
│   └── build.sh
└── legacy-readonly/             历史存档：v9 纯只读驱动 + 旧面板 App + 快照工具
    ├── kext/
    ├── app/
    └── tools/
```

**仓库只含源码，不含 `.kext` / `.app` 编译产物**，也不把自研二进制提交进 git。原因见
[docs/04-许可证与归属.md](../docs/04-许可证与归属.md)。

---

## 三、工作原理

```text
ACPI 方法 \_SB.INOU.ECRR(addr) / ECRW(addr, val)   （底层为 0xFED50000 eSPI 共享窗口）
        ↓
MechrevoEC.kext（匹配 INOU0000，IOLock 串行化读写，1 秒定时采样）
        ├─→ IORegistry 只读属性：CpuTemp / GpuTemp / CpuFanRpm / GpuFanRpm /
        │   CpuFanPwmRaw / GpuFanPwmRaw / PerfModeCode / MafanRaw / FanBoostActive /
        │   BoostOwned / CurveOwned / Seq / Failures / DriverVersion
        └─→ IOUserClient 白名单 selector（仅 6 个，绝不开放任意地址写）
                0: getVersion      → 返回 11
                1: readReg         → 读单个寄存器（限制 addr <= 0x1FFF）
                2: setPerfMode     → mode 0/1/2（写 0x727=0x00 后写 0x751 并回读校验）
                3: setFanBoost     → 0/1（写 0x767 bit2，延时确认 0x768 bit2 / 0x751 bit6）
                4: setFanSpeed     → 保留研究代码，正式 App 与 CLI 均不调用
                5: restoreAuto     → 清强冷位与临时标志，恢复自动风扇
```

读取仍走 `ECRR`，采样间隔从 v9 的 1.5 秒缩短为 1 秒；v11 **不再全窗口扫描 448 字节**
（旧 `FanMap` / `MidMap` / `HighMap` / `IPCMap` 已取消），改为每次采样精准读取 13 个寄存器，
开销更小、RPM 与温度更准。

---

## 四、编译

仅需安装 Command Line Tools（`xcode-select --install`），不需要完整 Xcode。
构建脚本已内置 `-module-cache-path "$HERE/.module-cache"`，避免沙箱环境下模块缓存写入受限。

```bash
cd panel/kext && ./build.sh      # 产物：panel/kext/MechrevoEC.kext
cd panel/app && ./build.sh       # 产物：panel/app/机械革命控制中心.app
cd panel/cli && ./build.sh       # 产物：mecctl / integration_test / test_conn
cd panel/widget && ./build.sh    # 产物：panel/widget/机械革命桌面组件.app
```

切换回旧版朴素界面：把 `app/classic/main.swift` 与 `app/classic/build.sh` 复制到 `app/` 覆盖后再运行 `./build.sh`。

---

## 五、部署与验证

### 5.1 安装驱动

1. 把编译好的 `MechrevoEC.kext` 放入内置 EFI 与 U 盘 EFI 的 `EFI/OC/Kexts/`。
2. 确认 `config.plist → Kernel → Add` 中已有 `MechrevoEC.kext` 条目且 `Enabled = true`
   （完整加载顺序见 [docs/kernel-add-reference.json](../docs/kernel-add-reference.json) 第 28 项）。
3. **重启生效**。`kmutil load` 在本机返回 `requires a reboot`（exit 28）或权限错误，无法热加载绕过重启。
4. 把编译好的 App 复制到 `/Applications/机械革命控制中心.app` 并运行（App 本身不碰 EFI，无需重启）。

### 5.2 验证驱动与读取

```bash
ioreg -c MechrevoEC -r -d 1 | grep -E "DriverVersion|ProbeOK|CpuFanRpm|GpuFanRpm|Failures"
# 期望：DriverVersion = 11、ProbeOK = Yes、CpuFanRpm / GpuFanRpm 为真实转速、Failures = 0

panel/cli/mecctl status
```

### 5.3 命令行控制（谨慎使用）

```bash
./mecctl mode 0      # 切办公（0 = 办公，1 = 均衡，2 = 狂暴）
./mecctl boost 1     # 开启一键强冷
./mecctl boost 0     # 关闭强冷
./mecctl restore     # 恢复自动风扇
./mecctl read 751    # 只读读取 0x751
```

> ⚠️ **短连接自动兜底**：`mecctl` 每次执行完立即关闭连接，驱动会自动恢复本连接接管的强冷状态。
> 因此 `mecctl boost 1` 只适合测试指令是否返回 `ret=0`，风扇可能在命令结束后几秒内回落。
> 需要持续强冷请使用 GUI 控制中心（保持窗口开启）或 `integration_test`。

---

## 六、已实测的寄存器语义

| 地址 | 含义 | 实测证据（2026-12-24 复测更正） |
|---|---|---|
| `0x464` / `0x465` | CPU 风扇 RPM（16 位大端） | 空闲/强冷实测约 6534 RPM；就藏在旧 `MidMap` 里，旧 App 未解析 |
| `0x46C` / `0x46D` | GPU 风扇 RPM（16 位大端） | 强冷实测约 6213 RPM |
| `0x75B` / `0x75C` | CPU / GPU 风扇 PWM 原始值（0–200） | 除以 2 即百分比，与转速档位同步变化 |
| `0x461` / `0x469` | 物理性能键档位状态（100/126/200） | 物理按键切换时同步变化；软件直接写 `0x751` 主要改 `0x751` |
| `0x449` | CPU 温度（℃） | 16 线程满载从 65℃ 升至 87℃，卸载回落（推翻旧「上限 56℃」结论） |
| `0x44F` | GPU 温度（℃） | 79–82℃（RTX 5060 Laptop 在 macOS 下无电源管理） |
| `0x751` | 主风扇模式控制字：办公 `0xA0`、均衡 `0x00`、狂暴 `0x10`、强冷叠加位 `0x40` | 切档 `ret=0` 且回读一致，三档占空比实测约 54% / 63% / 73% |
| `0x727` | 自定义模式开关：切标准档前先写 `0x00` | 与 `0x751` 配合切换三档稳定生效 |
| `0x767` bit2 / `0x768` bit2 | 一键强冷触发位 / 状态回读位（锁存确认需约 500ms） | 开启后 PWM 100%、转速拉满；关闭后恢复原档位 |
| `0x740` | EC ProjectId：本机为 `0x1A`（26） | 决定风扇协议分支（区别于 Intel 旷世平台 ProjectId `16`） |

旧面板显示「风扇档位 6」与恒定 `137` 的占空比是误导性展示（`0xD8` 与未换算的原始字节），v11 已全部替换为真实 RPM 与百分比占空比。

---

## 七、固件边界与已证伪项

以下路线已在真机实测验证**不生效**，后续不要重复盲试：

| 路线 | 实测结果 |
|---|---|
| 第三方 10 字节风扇曲线表（`0x0F21` / `0x0F71`） | 写入后 PWM 不变 |
| 官方 RAM Fan 1.5 16 点表（`0x0F00–0x0F5F`，含 `ApExist` 与 `0x726` bit7） | 32 个占空比字节回读全部一致，但 PWM 仍走默认曲线（该协议对应 ProjectId `16` 的 Intel 平台） |
| 手动 PWM 地址 `0x1804` / `0x1809` 经 `ECRR` 读写 | `ECRR` 读取全为 `0xFF`（裸窗口未映射），只能经 OEM WMI `GetSetULong` 访问 |
| 模拟物理性能键切档 | 内置键盘走 PS/2，性能键由 EC 固件直接处理，不上报 OS |

若未来要继续攻克「按任意百分比锁风扇转速」，唯一明确方向是在 Windows 下对 OEM 控制中心
（MGIC）的 WMI `GetSetULong` 调用做抓包对比，而不是继续用 `ECRW` 盲写曲线表。

---

## 八、踩坑与安全红线

1. **`KMOD_EXPLICIT_DECL` 必须写**：首版 v10 漏写该宏导致二进制缺少 `_kmod_info` 符号，OpenCore 预链接直接跳过（`kmutil load` 报 `kexts must have a _kmod_info symbol`）。
2. **macOS 26 下不要调基类 `externalMethod` 的分发器**：`callExternalMethod` 的严格参数计数比对会让带标量输入的调用全部返回 `kIOReturnBadArgument (0xE00002C2)`。v11 在 `MechrevoECUserClient::externalMethod` 内自行检查 selector 边界后直调处理函数，并校验 `arguments` 非空。
3. **控制就绪要看 UserClient `getVersion`**：不能只信 IORegistry 的 `DriverVersion` 属性（v9 驱动下 IORegistry 也可能读到残留值），App 与 `mecctl` 都已做 `IOConnectCallScalarMethod(selector=0)` 验证。
4. **绝不开放任意地址写接口**：驱动只暴露 6 个白名单 selector；`readReg` 限制地址上限 `0x1FFF`，写地址硬编码在驱动内部。
5. **不要写 `0x741` 或乱改 `0x7AB`**：保留 EC 固件对物理性能键的处理与默认行为。
6. 🔴 **不要启用 `SSDT-MechrevoData.aml`**（红线 R10）：2026-11-19 曾与 v7 驱动同时启用导致无法开机，元凶未定位。
7. **驱动权限与加载**：macOS 下放入 EFI 后确保 `root:wheel`、目录与文件 `755`；改 `config.plist` 禁用驱动时不要用 PowerShell `[xml]` 改布尔值。

---

## 九、回滚

回退到纯只读 v9 驱动不需要改 `config.plist`（`Kernel → Add` 条目相同）：

- macOS 下：用备份的 `MechrevoEC-v9.kext` 覆盖内置 EFI 的 `EFI/OC/Kexts/MechrevoEC.kext`，重启生效；同时删除 `/Applications/机械革命控制中心.app`（v11 专用控制 App 不要搭配 v9 驱动使用）。
- Windows 下：`mountvol S: /S` 挂载 ESP，把 `S:\EFI\OC\Kexts-backup-v9\MechrevoEC.kext` 复制回 `S:\EFI\OC\Kexts\MechrevoEC.kext`。
- 应急禁用驱动（进不了桌面时）：用文本编辑器把 `config.plist` 中 `MechrevoEC.kext` 条目的 `<key>Enabled</key><true/>` 改为 `<false/>`。

---

## 十、参考与致谢

本实现按公开协议文档自行编写源码，未直接拷入第三方源码。协议与思路参考：

| 参考项目 | 参考内容 | 许可证 / 链接 |
|---|---|---|
| RestrictEvents | `revpatch=cpuname` 与 NVRAM `revcpuname` 自定义处理器品牌名 | BSD-3-Clause · [acidanthera/RestrictEvents](https://github.com/acidanthera/RestrictEvents) |
| Linux 主线 `uniwill-laptop` | 风扇 RPM 大端寄存器、`PWM_MAX=200` 占空比、WMI `GetSetULong` 与手动 PWM 地址说明 | GPL-2.0 · [内核文档](https://docs.kernel.org/wmi/devices/uniwill-laptop.html) · [驱动源码](https://github.com/torvalds/linux/blob/master/drivers/platform/x86/uniwill/uniwill-acpi.c) |
| xjyzs 9955HX 补全计划 | 同机型三档值（`0xA0`/`0x00`/`0x10`）、`0x727` 自定义开关、离线物理键行为 | [Linux-fix](https://github.com/xjyzs/mechrevo-jiaoling-16-pro-2025-Linux-fix) · [控制面板](https://github.com/xjyzs/mechrevo-jiaolong-control-panel4linux) |
| Aut520/rmechrevo | `INOU0000` 协议实现与强冷状态恢复参考 | GPL-3.0 · [仓库](https://github.com/Aut520/rmechrevo) |
| XinLinYu/mechrevo-console | 强冷叠加位 `0x40` 与官方 RAM Fan 1.5 协议参考（本机固件未采纳该表） | MIT · [仓库](https://github.com/XinLinYu/mechrevo-console) |

详细技术因果与 EFI 集成见 [docs/09-EC驱动与性能面板.md](../docs/09-EC驱动与性能面板.md)。
