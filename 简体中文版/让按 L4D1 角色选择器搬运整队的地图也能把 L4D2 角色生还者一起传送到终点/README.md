# [L4D2] Survivor Slot Mirror

> 让按 L4D1 角色选择器搬运整队的地图也能把 L4D2 角色生还者一起传送到终点

插件文件：`l4d2_survivor_slot_mirror.smx`　源码：`l4d2_survivor_slot_mirror.sp`　gamedata：`l4d2_survivor_slot_mirror.txt`

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**

## 依赖插件

无硬依赖。

## 加载顺序

无前置依赖，可独立加载。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_survivor_slot_mirror.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_survivor_slot_mirror.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_slotmirror_enable` | `1` | 总开关（0：关闭 \| 1：开启） |
| `l4d2_slotmirror_debug` | `0` | 调试日志（0：关闭 \| 1：开启） |

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_survivor_slot_mirror.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_survivor_slot_mirror.smx
```

编译依赖：标准 include（sourcemod / dhooks）。

## Windows 测试环境搭建

1. **安装 Windows 服务端**：SteamCMD 下载 L4D2 Dedicated Server（AppID `222860`），`app_update 222860 validate`。
2. **安装 MetaMod:Source**：Windows 版 `mmsource-1.11.x`，解压到 `left4dead2/addons/metamod`，并配置 `left4dead2/addons/metamod.vdf`。
3. **安装 SourceMod**：Windows 版 SourceMod（建议 **1.11 / 1.12**），解压到 `left4dead2/addons/sourcemod`；启动后控制台 `meta list`、`sm version` 确认。
4. **确认 DHooks**：`sm exts list` 中应有 `dhooks`（SM 1.11+ 通常自带；若没有请单独安装 DHooks 扩展）。
5. **放置本插件**：将本插件目录中的 `left4dead2` 合并到服务器根目录（覆盖同名目录）。
6. **放置依赖**：按上文“依赖插件”安装；`sm plugins list` 确认依赖为 `running`。
7. **加载/重载**：控制台 `sm plugins load <插件名>`（或换图），再 `sm plugins list` 检查状态。
8. **看日志**：gamedata 加载失败会 `SetFailState`，错误在 `left4dead2/addons/sourcemod/logs/errors_*.log`。

> **Windows 签名只匹配 2243 版 `server.dll`。**服务器更新导致签名失效时需要重新生成。

## 测试要点

- 在 L4D1 角色选择器搬运整队的地图上，L4D2 角色生还者也应被传到终点。

## 备注

- 仅对使用 L4D1 角色选择器搬运整队的地图生效。

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV1TMC2ziEvb/)
