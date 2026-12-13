# [L4D2] Defibrillator Fix

> **硬依赖（2_ 组）**：本插件必须和 `2_删除签名复活的生还者尸体模型` 一起安装；本插件为它提供 `L4D2_OnSurvivorDeathModelCreated` 转发，缺少本插件时它会拒绝加载或无法获得尸体归属。  
> 原因：`l4d2_RemoveSurvivorDeathModel` 依赖本插件的 `L4D2_OnSurvivorDeathModelCreated` 转发来获得尸体归属信息；两者必须同时安装。



> 修复电击器复活时按角色索引选错生还者的问题

插件文件：`l4d2_defibrillator_fix.smx`　源码：`l4d2_defibrillator_fix.sp`　gamedata：`l4d2_defibrillator_fix.txt`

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
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_defibrillator_fix.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_defibrillator_fix.txt` |

## 控制台变量

（无 cvar）

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_defibrillator_fix.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_defibrillator_fix.smx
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

- 电击器复活时应复活“尸体对应的角色”，而不是按索引错位。

## 备注

- 本身不注册 cvar；对外提供 `L4D2_OnSurvivorDeathModelCreated` 转发，是 `l4d2_RemoveSurvivorDeathModel` 的前置。

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV15RC1zLEK7/)
