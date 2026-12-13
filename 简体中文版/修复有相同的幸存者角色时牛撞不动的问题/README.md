# [L4D2] 修复有相同的幸存者角色时牛撞不动的问题

> **硬依赖**：`sourcescramble.ext`、DHooks。
> 插件使用 `MemoryPatch` 和 DHook 修复 Charger 的碰撞标记逻辑。

插件文件：`Charger_Collision_patch.smx`  
源码：`Charger_Collision_patch.sp`  
gamedata：`charger_collision_patch.txt`

## 功能

- 修复多个生还者使用相同角色时，Charger 撞到其中一名玩家后，其他同角色玩家无法再次被撞动的问题。
- 修复 Charger 对同一目标多次碰撞时的标记限制。
- 保留原始插件对 Charger 撞击、投掷与音效的处理。
- 不修改生还者角色本身，也不修改阵营分配。
- 适用于需要同角色多人、克隆人角色的服务器。

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证
- SourceMod：**1.11+**（推荐 1.12）
- MetaMod:Source：**1.11+**
- 扩展：`sourcescramble.ext`、DHooks

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/Charger_Collision_patch.smx` | `left4dead2/addons/sourcemod/gamedata/charger_collision_patch.txt` |

## 备注

- 原始插件：Lux 的 `Charger_Collision_patch` v2.0.1。
- 源码保留原作者的 GPL 许可与版权说明。
- Windows 签名只匹配 2243 版 `server.dll`；服务器更新后需要重新生成。
