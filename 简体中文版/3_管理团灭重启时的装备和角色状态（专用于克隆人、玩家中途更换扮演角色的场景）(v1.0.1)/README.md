# [L4D2] 装备存档管理（专用于多人、克隆人、玩家中途更换扮演角色的场景）

> **硬依赖**：必须安装 `3_功能类扩展(sourcescramble.ext)`。
> 本插件使用 `<sourcescramble>` 的 `MemoryPatch` 修改过渡恢复函数。

插件文件：`l4d2_restart_equipment_manager.smx`  
源码：`l4d2_restart_equipment_manager.sp`  
gamedata：`l4d2_restart_equipment_manager.txt`

插件版本：**1.0.1**（2026-12-29）

## v1.0.1 更新内容

- `OnMapEnd` 清理插件缓存的原始 `KeyValues*` 裸指针、Bot 数据、改写记录和实体分配状态，并关闭 `RestoreByUserId` 内存补丁；还原后的条目置空。引擎生成的过渡装备存档不受影响。
- 过渡恢复与玩家存档恢复钩子补齐空指针/客户端索引/在局检查；运行中关闭 cvar 时先还原已改写存档并关闭补丁。
- 写入 `ModelName` 或补齐 Bot 装备前增加生还者模型校验（队伍 2、角色 0~7、非空、非 `models/infected/`），防止 `models/infected/hunter.mdl` 等非法模型污染存档。
- 兼容性：gamedata、cvar、命令均未改动；正常切图的装备恢复仍由引擎完成。

## 功能

- 团灭重启本章时，按玩家 `UserId` 恢复上一关保存的装备与角色状态。
- 支持同一角色多人、克隆人、玩家中途更换扮演角色的场景。
- 按 `UserId` 匹配存档，避免只按角色索引分配导致装备/角色错乱。
- 恢复内容包括角色、模型、装备、弹药、血量等过渡存档数据。
- 可选择 Bot 数据优先按模型名称或生还者角色匹配。
- 过渡 AI Bot 最大恢复数量使用运行时 `MaxClients`：
  - Windows：`MaxClients`
  - Linux：`MaxClients - 1`
- 可恢复超过原版 4 人的全部已保存过渡 Bot。
- 提供 `sm_ge`，玩家可放弃自己的过关存档，使其进入公共存档池。
- 引擎开始 `InfoChangelevel::SaveEntities` 后暂时锁定 `sm_ge`，直到下一张地图 `OnMapStart`，避免破坏下一张地图的过渡存档。
- 提供调试日志开关，便于排查存档匹配和恢复流程。

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带）
- MetaMod:Source：**1.11+**

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_restart_equipment_manager.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_restart_equipment_manager.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_restart_equipment_manager_enabled` | `1` | 是否启用团灭重启装备/角色恢复（0：否 \| 1：是） |
| `l4d2_restart_equipment_manager_choose_bot_data` | `1` | Bot 数据选择依据（0：模型名称 \| 1：生还者角色） |
| `l4d2_restart_equipment_manager_debug` | `0` | 调试日志（0：否 \| 1：是） |

## 命令

| 命令 | 权限 | 说明 |
|---|---|---|
| `sm_ge` | 所有人 | 放弃自己的过关存档，使其进入公共存档池 |

## 编译（可选）

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_restart_equipment_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_restart_equipment_manager.smx
```

编译依赖：标准 include（sourcemod / dhooks / sourcescramble）。

## Windows 测试环境

1. 安装 Windows 版 L4D2 Dedicated Server（AppID `222860`）。
2. 安装 MetaMod:Source `1.11+`。
3. 安装 SourceMod `1.11+` 与 DHooks。
4. 将本插件目录中的 `left4dead2` 合并到服务器根目录。
5. 控制台执行 `sm plugins list`，确认插件为 `running`。

> Windows 签名只匹配 2243 版 `server.dll`；服务器更新后需要重新生成。

## 测试要点

- 团灭后重启本章，检查装备和角色是否按 `UserId` 回到原玩家。
- 使用同角色多人或中途换角色，检查是否出现装备错配。
- `sm_ge` 可在开始保存过关实体前放弃自己的存档；保存期间会锁定到下一张地图。

## 翻译

`left4dead2/addons/sourcemod/translations/l4d2_restart_equipment_manager.phrases.txt`

支持简体中文、繁体中文、英文、日文。

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV1NRC2zNErd/)
