# l4d2_RemoveSurvivorDeathModel

> **硬依赖（2_ 组）**：本插件必须和 `2_修复电击器复活时按角色索引选错生还者的问题` 一起安装，否则不会运行。  
> 原因：`l4d2_RemoveSurvivorDeathModel` 依赖 `l4d2_defibrillator_fix` 提供的 `L4D2_OnSurvivorDeathModelCreated` 转发来获得尸体归属信息；缺少前置时本插件不会正常工作。



> 删除签名复活的生还者尸体模型

插件文件：`l4d2_RemoveSurvivorDeathModel.smx`　源码：`l4d2_RemoveSurvivorDeathModel.sp`　gamedata：`l4d2_RemoveSurvivorDeathModel.txt`

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**

## 依赖插件

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `l4d2_defibrillator_fix` | `L4D2_OnSurvivorDeathModelCreated` 转发 | 必须 |

## 加载顺序与硬依赖

本插件**硬依赖** `l4d2_defibrillator_fix`：
- `l4d2_defibrillator_fix` 未加载时，本插件会拒绝加载；
- 请先确保 `l4d2_defibrillator_fix` 为 `running` 状态，再加载本插件。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_RemoveSurvivorDeathModel.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_RemoveSurvivorDeathModel.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_remove_survivor_deathmodel_unowned` | `1` | 是否自动删除没有索引的尸体（0：否 \| 1：是） |

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_RemoveSurvivorDeathModel.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_RemoveSurvivorDeathModel.smx
```

编译依赖：标准 include（sourcemod / dhooks）以及 `l4d2_defibrillator_fix.inc`（随开源包提供）。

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

- 签名复活后对应尸体模型应被删除；无主尸体按 cvar 清理。

## 备注

- 必须与 `l4d2_defibrillator_fix` 同时安装，否则收不到尸体创建事件。
