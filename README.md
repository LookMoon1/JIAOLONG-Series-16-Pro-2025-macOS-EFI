# MECHREVO JIAOLONG 16 Pro · macOS 26 Tahoe OpenCore EFI

[![macOS](https://img.shields.io/badge/macOS-26.7.3%20Tahoe-000000?logo=apple&logoColor=white)](#)
[![OpenCore](https://img.shields.io/badge/OpenCore-DBG--109--2026--11--08-blue)](#)
[![Release](https://img.shields.io/badge/Release-v1.3.0-brightgreen?logo=github)](https://github.com/LookMoon1/JIAOLONG-Series-16-Pro-2025-macOS-EFI/releases/tag/v1.3.0)
[![CPU](https://img.shields.io/badge/CPU-Ryzen%209%209955HX-E2231A?logo=amd&logoColor=white)](#)
[![GPU](https://img.shields.io/badge/GPU-RTX%205060%20Laptop-76B900?logo=nvidia&logoColor=white)](#)

一台 **AMD Ryzen 9 9955HX** + **NVIDIA RTX 5060 Laptop**（内屏 MUX 独显直连）的机械革命蛟龙 16 Pro 潮玩版，
基于 [NullMoth 1401](https://github.com/nullmoth/1401) 与 [NullMoth NVIDIA 3.0](https://github.com/nullmoth/nvidia-macos-driver)
运行 **macOS 26 Tahoe**，支持内置硬盘直接引导，并附带自研 EC 控制中心。

> **English**: OpenCore EFI for macOS 26 Tahoe on MECHREVO JIAOLONG 16 Pro 2025
> (Ryzen 9 9955HX, RTX 5060 Laptop MUX-direct, MT7922 Wi-Fi). Built-in EFI boot, working GPU Metal,
> keyboard, trackpad, Wi-Fi and audio, plus a custom SwiftUI EC Control Center (fan RPM/PWM monitoring,
> performance profiles and one-click boost).

## 本篇内容

- [一、核心亮点](#一核心亮点)
- [二、项目现状一览](#二项目现状一览)
- [三、硬件与固件环境](#三硬件与固件环境)
- [四、快速开始](#四快速开始)
- [五、机械革命控制中心（自研）](#五机械革命控制中心自研)
- [六、仓库结构与关键配置](#六仓库结构与关键配置)
- [七、已知问题、文档索引与许可证](#七已知问题文档索引与许可证)

---

## 一、核心亮点

| 亮点 | 现状说明 |
|---|---|
| 内置盘直接引导 | BIOS `Hard Drive BBS Priorities` 配置后脱离 U 盘开机，Windows 双系统菜单自动识别（见 [docs/07](docs/07-内置EFI引导修复.md)） |
| 独显直连 Metal 加速 | RTX 5060 Laptop 8 GB 由 NullMoth 3.0 驱动接管内屏，控制中心背光滑块可用 |
| MT7922 原生 Wi-Fi | 使用 YYavicWiFi 0.8.0 接入 macOS 原生网络栈，2.4G/5G 正常连接（见 [docs/02](docs/02-关键配置与踩坑.md) 第三节） |
| Tahoe 声卡修复 | macOS 26 移除 AppleHDA 后改用 `VoodooHDA_BL` 3.7.1，扬声器、耳机孔与麦克风均可用（见 [docs/08](docs/08-内置声卡修复.md)） |
| CPU 品牌名正常显示 | `revpatch=sbvmm,cpuname` + RestrictEvents，「关于本机」显示 `AMD Ryzen 9 9955HX 16-Core Processor` |
| 自研 EC 控制中心（v1.3.0） | `MechrevoEC` v11 驱动 + SwiftUI 原生 App：读取真实风扇转速与温度、软件切换三档性能模式与一键强冷 |

---

## 二、项目现状一览

| 功能 | 状态 | 实现方案 / 简短备注 |
|---|---|---|
| 系统与桌面 | ✅ | macOS 26.7.3 (25G342)，OpenCore DBG-109（1.0.9 dev），静默启动 |
| 内置硬盘引导 | ✅ | 无需 U 盘；`LauncherOption=Disabled` 保护 BIOS 启动顺序 |
| 显卡与 Metal | ✅ | RTX 5060 Laptop，NullMoth 3.0（核显 Radeon 610M 无驱动，已禁用） |
| 内屏亮度调节 | ✅ | `nvrmacpibl=1`，滑块与 Fn+F11/F12 均可用 |
| 内建键盘 / Fn 键 | ✅ | VoodooPS2Controller；音量、亮度、键盘背光、静音等 Fn 组合键可用 |
| 触控板 | ✅ | VoodooI2C + VoodooI2CHID（`-vi2c-force-polling`） |
| Wi-Fi | ✅ | MT7922 + YYavicWiFi 0.8.0 + `-yyavicnoverify` |
| 内置声卡 | ✅ | VoodooHDA 3.7.1 BL（扬声器 / 耳机孔 / 麦克风） |
| 处理器型号显示 | ✅ | RestrictEvents 自定义品牌名，正常显示 AMD Ryzen 9 9955HX |
| 风扇转速与温度监控 | ✅ | 自研 `MechrevoEC` v11：CPU/GPU RPM、占空比百分比、温度 |
| 性能档位切换 | ✅ | 机身物理性能键可用，控制中心也可软件切办公 / 均衡 / 狂暴 |
| 一键强冷散热 | ✅ | 控制中心一键开启 / 退出强冷，退出 App 自动恢复 EC 自动调速 |
| Windows 双系统启动 | ✅ | OpenCore 菜单自动列出 Windows Boot Manager |
| 睡眠 / 唤醒 | ⚠️ | 未系统验证，部分睡眠入口存在已知现象（见 [known-issues](known-issues/README.md)） |
| 蓝牙 | ⚠️ | BlueToolFixup + SimpleMtkBtFw 可配对连接，传输可用性未系统验证 |
| 有线网口 / 电池百分比 | ❌ | YT6801 无 macOS 驱动；`SSDT-EC` 隐藏真实 EC 以保启动 |

> 💡 已知限制、固件边界、未验证项与排错步骤已统一放在 [`known-issues/`](known-issues/README.md)，首页不再展开。

---

## 三、硬件与固件环境

| 项目 | 规格 / 版本 |
|---|---|
| 机型与主板 | MECHREVO JIAOLONG 蛟龙 16 Pro 潮玩版 2025（`Series-X6FR55xx`，EC ProjectId `0x1A`） |
| BIOS | AMI `N.1.15MRO19`（无 Above 4G / ReBAR 菜单项） |
| CPU | AMD Ryzen 9 9955HX（Zen5，16 核 32 线程） |
| 独显 | NVIDIA GeForce RTX 5060 Laptop `10DE:2D19`（内屏 MUX 直连） |
| 内存 | 32 GB DDR5（16 GB 及以上均可参考） |
| 无线网卡 | MediaTek MT7922（RZ616，Wi-Fi 6E）+ 蓝牙半部 |
| 声卡 | Senary SN6140 `14F1:1F87`（HDA 控制器 `1022:15E3`） |
| SMBIOS | `MacBookPro16,2` |
| 引导器 | OpenCore `DBG-109-2026-11-08`（1.0.9 dev，**请勿用官方 1.0.8 覆盖降级**） |

> ⚠️ 本 EFI 针对上述**特定配置**调校（尤其是 `ExitBootServicesDelay=3000` 与 PCI 配置相关 quirk），
> 非通用 EFI，其它机型请勿直接照搬。

---

## 四、快速开始

### 4.1 确认仓库版本形态（重要）

本 git 仓库**不包含任何 `.kext` 二进制**（遵守 GPL 源码附带义务），因此 `config.plist` 中
`Kernel → Add` 为空数组。你有两种使用方式：

| 方式 | 适合谁 | 需要做什么 |
|---|---|---|
| 仓库纯配置（git 本仓库） | 想自己组 kext 或参考配置的人 | 按 [docs/03-Kext清单.md](docs/03-Kext清单.md) 下载 kext，按 [kernel-add-reference.json](docs/kernel-add-reference.json) 的 28 条顺序放入 `EFI/OC/Kexts/` 并填入 `Kernel → Add` |
| Release 发布包或本地完整 EFI | 想直接复用完整 kext 目录的人 | 注意 git tag 附带的 zip 同样为纯配置版；含完整 kext 的包仅限本人本地备份（见 `EFI-分发包/` 说明） |

### 4.2 四步完成部署

1. 生成自己的三码（必做）：用 [GenSMBIOS](https://github.com/corpnewt/GenSMBIOS) 或 [OCAT](https://github.com/ic005k/OCAuxiliaryTools)
   为 `MacBookPro16,2` 生成 `SystemSerialNumber`、`MLB`、`SystemUUID` 与 `ROM`，填入 `EFI/OC/config.plist → PlatformInfo → Generic`。
2. 校验配置：

```bash
python3 scripts/validate.py EFI/OC/config.plist
# 有 ocvalidate 时一并执行，期望输出 No issues found
ocvalidate EFI/OC/config.plist
```

3. 写入 EFI 分区：将 `EFI/` 覆盖到目标 ESP 根目录（更新配置时先备份自己的三码）。装完系统后还需在 macOS 内运行
   [NullMoth NVIDIA 3.0 驱动](https://github.com/nullmoth/nvidia-macos-driver) 自带的 `install.sh`。
4. BIOS 设置：`Secure Boot → Disabled`；若要脱离 U 盘，进 `Boot → UEFI Hard Disk Drive BBS Priorities`
   把第一启动项设为 OpenCore，按 F10 保存。

完整步骤与安装期故障排查见 [docs/05-安装指南.md](docs/05-安装指南.md)。

---

## 五、机械革命控制中心（自研）

Windows 下官方控制中心（MGIC）无法在 macOS 运行，本项目针对 Uniwill EC（`INOU0000`）自行编写了驱动与原生 App：

| 组成 | 目录 | 功能 |
|---|---|---|
| `MechrevoEC` v11 驱动 | [panel/kext/](panel/kext/) | 通过 ACPI `ECRR/ECRW` 采样与 6 个 `UserClient` 白名单接口控制，无需自定义 SSDT |
| SwiftUI 控制中心 App | [panel/app/](panel/app/) | 双环形风扇 PWM/RPM 仪表、温度胶囊、三档模式卡片、一键强冷开关、「退出恢复自动」开关 |
| 命令行工具 | [panel/cli/](panel/cli/) | `mecctl`（查看状态/切档/强冷/恢复自动/读寄存器）与长连接集成测试 |
| 桌面悬浮组件 | [panel/widget/](panel/widget/) | 桌面图层轻量悬浮窗，不占 Dock、可拖动，兼容 v11 与 v9 驱动属性 |
| 键盘映射脚本 | [panel/keymap/](panel/keymap/) | 可选 `Ctrl` 与 `Command` 互换（纯用户态 `hidutil` + LaunchAgent，随时一键还原） |

编译仅需安装 Command Line Tools（无需完整 Xcode）：

```bash
cd panel/kext && ./build.sh    # 编译驱动后放入 EFI/OC/Kexts 并重启加载
cd panel/app && ./build.sh     # 编译出 机械革命控制中心.app，复制到 /Applications 即可
```

驱动原理、实测寄存器表、固件边界（本机不支持任意百分比锁风扇转速）与回滚方法见
[panel/README.md](panel/README.md) 和 [docs/09-EC驱动与性能面板.md](docs/09-EC驱动与性能面板.md)。

---

## 六、仓库结构与关键配置

```text
EFI/
├── BOOT/                  bootx64.efi
└── OC/
    ├── OpenCore.efi       DBG-109-2026-11-08
    ├── config.plist       核心配置（三码已占位，Kernel/Add 为空，待按 4.1 填入 kext）
    ├── ACPI/              7 个 SSDT（不含禁用的自定义实验 SSDT）
    └── Drivers/           5 个基础 UEFI 驱动
panel/                     自研控制中心源码（kext / app / cli / widget / keymap / legacy-readonly）
known-issues/              已知问题、硬件边界、排错指南与回滚救援文档
docs/                      硬件兼容性、踩坑因果、kext 清单、许可证、安装与专题修复文档
scripts/                   validate.py / validate.sh（配置校验）与 check_style.py（排版检查）
```

当前生效的 `boot-args`（校验脚本会逐项检查关键参数）：

```text
debug=0x100 keepsyms=1 -amfipassbeta -vi2c-force-polling revpatch=sbvmm,cpuname
nvfb=1 nvaccel=1 nvfbheads=4 -nvkmsnosmooth amfi_get_out_of_my_way=0x1
amfi=0x80 ipc_control_port_options=0 gfxrst=4
nvrmacpibl=1 yyavic-cc=CN -yyavicnoverify
```

> ⚠️ **安全底线**：`Misc → Boot → LauncherOption` 必须保持 `Disabled`；`MechrevoEC.kext` 只使用驱动内置白名单接口；
> 自研实验表 `SSDT-MechrevoData.aml` **必须保持禁用**（曾导致无法开机，元凶未定位，见 `AGENTS.md` R10）。

---

## 七、已知问题、文档索引与许可证

### 7.1 已知问题与使用提示入口

| 分类 | 位置 |
|---|---|
| 已知问题总索引与状态图例 | [known-issues/README.md](known-issues/README.md) |
| Fn 键逐键实测表、Fn+F1 睡眠现象、键盘映射 | [known-issues/keyboard-and-sleep.md](known-issues/keyboard-and-sleep.md) |
| 风扇控制固件边界、有线网口、电池、分辨率、蓝牙 | [known-issues/hardware-limitations.md](known-issues/hardware-limitations.md) |
| Wi-Fi build 绑定风险、排错日志、驱动救援与回滚 | [known-issues/pitfalls-and-debug.md](known-issues/pitfalls-and-debug.md) |
| 交给 AI 助手维护时的安全红线 | [AGENTS.md](AGENTS.md)（R1–R10） |

### 7.2 主要文档索引

| 文档 | 内容 |
|---|---|
| [docs/01-硬件与兼容性.md](docs/01-硬件与兼容性.md) | 硬件清单、兼容性总表与参考机型对照 |
| [docs/02-关键配置与踩坑.md](docs/02-关键配置与踩坑.md) | 每个关键配置值的因果、已证伪清单、PCI 卡点根因 |
| [docs/03-Kext清单.md](docs/03-Kext清单.md) | 21 个主 kext 的版本、来源与加载顺序 |
| [docs/04-许可证与归属.md](docs/04-许可证与归属.md) | 为什么不含 kext 二进制、再分发许可义务 |
| [docs/05-安装指南.md](docs/05-安装指南.md) | 三码生成、写入 EFI、BIOS 与常见安装问题 |
| [docs/06-参考文献.md](docs/06-参考文献.md) | 方案出处与协议参考项目致谢 |
| [docs/09-EC驱动与性能面板.md](docs/09-EC驱动与性能面板.md) | EC 驱动 v11 技术细节与历史事故记录 |
| [panel/README.md](panel/README.md) | 控制中心完整编译、部署与使用手册 |

### 7.3 许可证、致谢与免责

- 本仓库配置与 `panel/` 自研源码按 MIT 许可发布；OpenCore 本体与基础 Drivers 版权归各自作者（BSD-3-Clause）。
- 感谢 [NullMoth](https://github.com/nullmoth)、[YYavicWiFi](https://github.com/yusufcanyavic/YYavicWiFi)、
  [Acidanthera](https://github.com/acidanthera)、[VisualTechStudio](https://github.com/VisualTechStudio/ASUS-TX-Gaming-7Pro-Ryzen-CN-OpenCore-EFI)
  （PCI 卡点修复参考方案来源）、[Dhinak G.](https://github.com/dhinakg)，以及 `uniwill-laptop` / `rmechrevo` / `xjyzs` 等协议参考项目。
- **免责声明**：在非 Apple 硬件上安装 macOS 不受 Apple EULA 允许，本仓库仅供技术研究与学习交流。
  刷写或修改 EFI 存在无法开机、数据丢失等风险，操作前请务必备份原有 ESP 与重要数据。
