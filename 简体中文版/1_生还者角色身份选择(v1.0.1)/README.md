# All_round_survivor_identity_select

> **硬依赖（1_ 组）**：本插件必须与同组另外三个插件一起安装，否则不会运行或会报 `Native not found`。  
> 原因：需要`l4d2_survivor_set_manager` 提供 `L4D2_SurvivorSet_GetEffective()` 等当前地图真正的角色索引池的 native；`l4d2_survivor_identity_setleast` 提供 `L4D2_SetLeast_Run()` / `L4D2_SetLeast_IsAvailable()`，二者互为硬依赖；`l4d2_survivor_identity_manager` 与 `All_round_survivor_identity_select` 都依赖这些 native。编译还依赖同组提供的 `l4d2_survivor_set.inc`。



> 生还者角色身份选择

插件文件：`All_round_survivor_identity_select.smx`　源码：`All_round_survivor_identity_select.sp`　gamedata：`All_round_survivor_identity_select.txt`

插件版本：**1.0.1**（2026-12-29）

## v1.0.1 更新内容

- `GetModelIndex` / `IsGettingUp` 的模型缓冲扩大到 64 字节，先校验 `models/survivors/survivor_` 前缀和长度，再读取角色特征位。
- `SetCharacterInfo` 增加 `modelIndex` 范围检查；在 `SetEntityModel` 前补 `PrecacheModel`。
- `GetSurvivorSetMap` 增加地图就绪保护（`g_bMapStarted`），`g_cPrecacheAllSur` 增加空指针防护。
- 行为边界：本插件用于标准模型选角；非标准路径的自定义模型不再被 `GetModelIndex` 识别，自定义模型服务器请使用身份管理器或自己的角色选择器。

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**

## 依赖插件

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `l4d2_survivor_set_manager` | `L4D2_SurvivorSet_GetEffective()` native | 必须 |
| `left4dhooks` | `L4D_GetLastKnownArea` 等 native | 必须 |

## 加载顺序

先加载依赖：`l4d2_survivor_set_manager`、`left4dhooks`，再加载本插件。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/All_round_survivor_identity_select.smx` | `left4dead2/addons/sourcemod/gamedata/All_round_survivor_identity_select.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `All_round_survivor_identity_select_enable` | `1` | 是否允许玩家使用 sm_csm 自选角色？（0：禁止玩家自选 \| 1：允许玩家自选） |
| `All_round_csm_safearea_only` | `1` | 是否限制玩家仅能在安全区内使用 csm 更换角色（0：全图可用 \| 1：仅安全区可用） |
| `All_round_identity_repeat` | `1` | 是否禁止生还者选择重复角色（0:允许重复角色 \| 1:禁止重复角色） |
| `All_round_block_cross_generation` | `1` | 是否禁止切换异代角色？（0：关闭此限制 \| 1：一代地图禁止切换至二代角色，二代地图禁止切换至一代角色） |
| `All_round_csm_admin_flags` | `` | 允许使用 csm 命令的权限标识（（参考 admin_levels.cfg），留空：所有人可用, z：仅root可以使用） |
| `All_round_survivor_identity_debug` | `0` | 是否输出本插件的调试日志（0：否 \| 1：是） |

## 命令

| 命令 | 权限 | 说明 |
|---|---|---|
| `sm_csm` | 所有人 | 生还者玩家更换自己扮演的角色 |

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_survivor_identity_select.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_survivor_identity_select.smx
```

编译依赖：`-i left4dead2/addons/sourcemod/scripting/include`（包内已含所需 .inc）。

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

- `sm_csm` 在安全区/战斗区、重复角色、跨代角色下的限制是否符合 cvar。

## 备注

- 编译需要 `l4d2_survivor_set.inc`；运行需要 `l4d2_survivor_set_manager`。

## 翻译

left4dead2/addons/sourcemod/translations/All_round_survivor_identity_select.phrases.txt

支持简体中文（chi）、繁体中文（zho）、英文（en）、日文（jp），由 SourceMod 按客户端语言自动选择。
