# [L4D2] Survivor Set Manager

> **硬依赖（1_ 组）**：本插件必须与同组另外三个插件一起安装，否则不会运行或会报 `Native not found`。  
> 原因：需要`l4d2_survivor_set_manager` 提供 `L4D2_SurvivorSet_GetEffective()` 等当前地图真正的角色索引池的 native；`l4d2_survivor_identity_setleast` 提供 `L4D2_SetLeast_Run()` / `L4D2_SetLeast_IsAvailable()`，二者互为硬依赖；`l4d2_survivor_identity_manager` 与 `All_round_survivor_identity_select` 都依赖这些 native。编译还依赖同组提供的 `l4d2_survivor_set.inc`。

   为了防止 Identity_of_l4d2_in_l4d1_map 被设置为0时，场上还残留着索引4-7的角色，本插件要求Identity_of_l4d2_in_l4d1_map被设置为0时，自动触发配套的角色整理。


> 管理引擎角色索引池（一代/二代）（支持完全动态切换，cvar变更即刻生效，无效重载地图），并向其它插件提供查询接口

插件文件：`l4d2_survivor_set_manager.smx`　源码：`l4d2_survivor_set_manager.sp`　gamedata：`l4d2_survivor_set_manager.txt`

插件版本：**1.0.2**（2026-12-29）

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**

## 依赖插件

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `l4d2_survivor_identity_setleast` | 提供 `L4D2_SetLeast_Run` / `L4D2_SetLeast_IsAvailable` | 必须 |

## 加载顺序

本插件与 `l4d2_survivor_identity_setleast` **互为硬依赖，必须同时安装**。两者在 `OnConfigsExecuted` 阶段才互相调用，SourceMod 按文件名加载通常不会出问题；如果其中一个报 “Native not found”，对两个插件各执行一次 `sm plugins reload` 即可。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_survivor_set_manager.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_survivor_set_manager.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `Identity_of_l4d2_in_l4d1_map` | `0` | 是否在 L1D1 地图启用 L4D2 角色集合（survivor_set = 2）（0：否 \| 1：是） |
| `l4d2_survivor_set_manager_debug` | `0` | 调试日志（0：关闭 \| 1：开启） |

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_survivor_set_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_survivor_set_manager.smx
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

- 切换 `Identity_of_l4d2_in_l4d1_map` 后角色池与整理行为应立即变化；`sm_setleast` 仍可用。

## BUG 修复

### v1.0.2 — 跨图预缓存一致性、调用约定与 setleast 可选依赖（2026-12-29）

- 修正 `CTerrorGameRules::GetSurvivorSet` / `FastGetSurvivorSet` 两个静态函数 Detour 的调用约定：`CallConv_THISCALL` → `CallConv_CDECL`。
- `OnMapEnd` 清除 `g_bMapReady`，使下一张图在 `OnMapStart` 之前的预缓存阶段不再沿用上一张图强制返回的 `2`；未就绪阶段透传原生值/读取当前 mission，进入 `OnMapStart` 后恢复 v1.0.1 的缓存热路径。
- `L4D2_SetLeast_Run` / `L4D2_SetLeast_IsAvailable` 标为可选 native，并在调用前检查 `GetFeatureStatus`；注册 `l4d2_survivor_set_manager` 插件库，兼容晚加载。
- 兼容性：cvar、配置、native、forward 均无行为变化；v1.0.1 的电锯性能修复保留（热路径仍不执行 SDKCall）。

### v1.0.1 — 电锯持续攻击卡顿

- **现象：** 按住电锯左键持续攻击约 2 秒后，服务器 CPU 占用会明显飙升；松开左键后立刻恢复。场上没有感染者或攻击目标时也会出现，与电锯攻击间隔无关。
- **原因：** 引擎的 `CChainsaw` 在进入 ACTIVE 状态 2 秒后会每帧重试 `ChainsawUsed` 语音；每次语音都会通过 `CTerrorPlayer::ModifyOrAppendCriteria` 收集响应条件，并反复调用 `FastGetSurvivorSet`。v1.0.0 的 `FastGetSurvivorSet` 钩子每次调用都会执行 `ReadMissionSet()`（包含两次 SDKCall），导致频繁读取 mission 并拖高 CPU。vprof 采样中为 56,003 次调用、83 秒样本内自身耗时约 13.6 秒。
- **修复：** 缓存地图 mission 的原始 `survivor_set` 值与当前生效索引池；换图以及 `Identity_of_l4d2_in_l4d1_map` 变化时失效缓存；热路径只读取缓存。
- **功能影响：** 纯性能修复，不改变原有功能。公共 native/forward、cvar、配置路径、角色池规则以及身份/选角功能均未改动；客户端无需更新。理论上更新前后功能表现完全一致。

## 备注

- 与 `l4d2_survivor_identity_setleast` 互为硬依赖；cvar 改动会自动触发一次角色整理。

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV1dSC1zmECq/)
