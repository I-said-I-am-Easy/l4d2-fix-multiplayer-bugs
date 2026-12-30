# [L4D2] 整理场上的生还者角色

> **硬依赖（1_ 组）**：本插件必须与同组另外三个插件一起安装，否则不会运行或会报 `Native not found`。  
> 原因：需要`l4d2_survivor_set_manager` 提供 `L4D2_SurvivorSet_GetEffective()` 等当前地图真正的角色索引池的 native；`l4d2_survivor_identity_setleast` 提供 `L4D2_SetLeast_Run()` / `L4D2_SetLeast_IsAvailable()`，二者互为硬依赖；`l4d2_survivor_identity_manager` 与 `All_round_survivor_identity_select` 都依赖这些 native。编译还依赖同组提供的 `l4d2_survivor_set.inc`。



> 整理场上的生还者角色，使重复次数最少

插件文件：`l4d2_survivor_identity_setleast.smx`　源码：`l4d2_survivor_identity_setleast.sp`　gamedata：`l4d2_survivor_identity_setleast.txt`

插件版本：**1.0.1**（2026-12-29）

## v1.0.1 更新内容

- `SetCharacterInfo` 增加 `modelIndex` 范围检查。
- 标准模型尚未预缓存时，在 `SetEntityModel` 前补 `PrecacheModel`。
- 角色/模型整理规则不变：仍按标准角色表和当前索引池整理；自定义模型不在此插件职责范围内。

## 自定义模型与预缓存

- 本插件只预缓存并应用**标准生还者模型**（`g_sSurModels`），不管理也不预缓存服务器自定义模型；因此本插件本身不需要为自定义模型额外预缓存。
- v1.0.1 的 `PrecacheModel` 兜底仅针对上述标准模型。
- 执行整理角色（`sm_setleast` / `L4D2_SetLeast_Run`）时，本插件会把生还者设为标准模型，统计重复角色时也不会识别自定义模型；在自定义模型服务器上可能把自定义外观覆盖为标准模型。需要保留自定义模型外观时，请不要用本插件整理，或改用支持自定义模型的方案。
- 如果自定义模型由其他插件提供，请让该插件在换图阶段完成预缓存，并确保客户端拥有模型文件；这个插件可以是服务器的换模/角色选择器插件，本插件自身不会预缓存自定义模型。

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**

## 依赖插件

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `l4d2_survivor_set_manager` | 与 manager 互相依赖；本插件提供 `L4D2_SetLeast_Run` / `L4D2_SetLeast_IsAvailable` | 必须 |

## 加载顺序

先加载依赖：`l4d2_survivor_set_manager`，再加载本插件。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_survivor_identity_setleast.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_survivor_identity_setleast.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_survivor_identity_setleast_l4d1_home` | `1` | 是否在L4D1地图的角色池被修改为L4D2时，整理角色时让L4D1角色优先出场？（0：否 \| 1：是） 需要 l4d2_survivor_set_manager。本项需要慎重设置，建议查看源码的cvar注册处！ |
| `l4d2_survivor_identity_setleast_debug` | `0` | 调试日志（0：关闭；1：开启） |

## 命令

| 命令 | 权限 | 说明 |
|---|---|---|
| `sm_setleast` | ADMFLAG_ROOT | 重新将所有生还者角色设置为重复次数最少的 |

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_survivor_identity_setleast.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_survivor_identity_setleast.smx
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

- 执行 `sm_setleast` 后所有生还者角色应整理为重复次数最少。

## 备注

- 与 `l4d2_survivor_set_manager` 互为硬依赖，缺一不可。

## 客户端限制与 `l4d2_survivor_identity_setleast_l4d1_home`

- 客户端的地图仍然是 L4D1，这会导致索引变成 4-7 的 L4D1 角色不会在客户端的 Tab 栏中显示（因为 4-7 的索引本来是为 DLC1 守卫者阵营准备的，守卫者被阻止占用客户端的 Tab 显示）。
- 在 L4D1 地图，客户端的手臂模型只能是 L4D1 角色的模型；只有服务端修改了角色读取，客户端并不知道，这些都是客户端的限制，服务端插件无法解决。
- 同时有一些三方地图的脚本会使用角色索引做判据。例如魂斗罗会给索引为 0-3 的玩家分配技能；如果服务器修改了角色读取，本来给 L4D1 角色的技能就会给到 L4D2 角色。
- 因此 `l4d2_survivor_identity_setleast_l4d1_home` 这项 cvar 要慎重：如果你比较在乎演出体验，不希望二代角色在一代地图占据掉一代角色的主场，可以在官方地图将 `l4d2_survivor_identity_setleast_l4d1_home` 设置为 `1`；除此之外的情况，都不建议设置为 `0`。
