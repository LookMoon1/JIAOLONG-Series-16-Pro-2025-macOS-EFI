# 历史存档：v9 纯只读驱动与旧性能面板（2026-11-19）

> 本目录是 **v1.2.0 时期**的只读实现存档，仅用于历史对照、回滚编译或桌面组件数据源参考。
> 当前主线已升级为上级目录的 **v11 驱动 + SwiftUI 控制中心**，新部署请优先使用上级目录。

## 目录内容

| 子目录 | 内容 | 说明 |
|---|---|---|
| `kext/` | `MechrevoEC.cpp`（v9，`CFBundleVersion=1.0`） | 每 1.5 秒扫描 `0x0D0`–`0x0DF`、`0x430`–`0x4AF`、`0x700`–`0x7FF`、`0xEA0`–`0xECF` 发布 `FanMap` / `MidMap` / `HighMap` / `IPCMap`，全程只读 |
| `app/` | 旧「机械革命性能面板.app」源码（AppKit） | 依赖 v9 的 `MidMap`/`FanMap` 属性，并额外读取系统 `NVAccel` 显存/GPU 利用率；**不能搭配 v11 驱动使用**（v11 不再发布窗口 Map） |
| `tools/` | `ecdump.c` 与 `watch.sh` | 打印驱动 IORegistry 快照（`ecdump` 对 v11 也能打印离散属性，但旧 Map 解读仅适用 v9） |

## 与 v11 的兼容性边界

- 桌面组件 `../widget/` 已同时兼容 v9 与 v11，可直接搭配任意一版驱动。
- 旧面板 `app/` 与 v9 驱动绑定；v9 驱动 + v11 控制中心同样不兼容（控制 App 需要 v11 UserClient）。
- 回滚到 v9 驱动时，请一并使用本目录的 `kext/` 与 `app/`。

编译方式见各子目录 `build.sh` 与上级 [panel/README.md](../README.md)。
