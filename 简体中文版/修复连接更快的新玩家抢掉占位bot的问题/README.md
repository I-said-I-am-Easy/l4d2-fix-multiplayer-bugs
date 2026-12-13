# [L4D2] 修复连接更快的新玩家抢掉占位 Bot 的问题

> 本 README 记录实际触发原因。问题并不是“新玩家直接抢占上一关玩家的占位 Bot”，而是过渡结束同一帧的 `SpawnCheck` 竞态。

插件文件：`l4d2_transition_wrest_fix.smx`  
源码：`l4d2_transition_wrest_fix.sp`  
gamedata：`l4d2_transition_wrest_fix.txt`

## 实际原因

过渡阶段的实际顺序是：

```text
1. 引擎为上一关玩家创建占位 Bot
   → 占位 Bot 带有 m_humanSpectatorUserID

2. 此时其他空闲 AI Bot 还没有创建

3. 老玩家处置阶段结束的同一帧
   → 最后一个生还者/占位 Bot 仍在创建或尚未完成计数

4. All_round_team_manager 的 SpawnCheck 被立即解禁
   → 此时读取到的生还者人数可能是 0

5. SpawnCheck 认为生还者数量不足
   → SpawnSurBot 创建了一个额外的 AI Bot

6. 连接更快的新玩家接管的是这个额外 Bot
   → 看起来像“抢走了占位 Bot”
```

因此真正的问题是：

```text
过渡阶段结束同帧
+ SpawnCheck 立即执行
+ 当时人数统计为 0
→ 插件额外创建了一个 Bot
```

不是：

```text
新玩家直接通过 IsHumanSpectatorValid 抢走了旧玩家的占位 Bot
```

## 当前实际修复

### All_round_team_manager

- 老玩家处置阶段结束后，`SpawnCheck` 延迟 1 秒再解禁。
- 延迟期间 `SpawnSurBot` 也禁止创建 Bot。
- `GetSurvivorPlayerCount()` 将带 `m_humanSpectatorUserID` 的生还者 Bot 计为一名玩家生还者。
- `sm_join` / `sm_join2` 在场上已有生还者或闲置者时不再创建 Bot。

### l4d2_transition_wrest_fix

本插件保留两项过渡处理：

- 在 `CreateInfoTransitioningPlayers` 创建占位 Bot 后，提前调用 `RestoreTransitionedSurvivorBots`。
- Hook `DD::CDirector::IsHumanSpectatorValid`，保护仍然有效的过渡占位 Bot。

它不是上述 `SpawnCheck` 竞态的修复主体；该竞态由 `All_round_team_manager` 的延迟和人数统计逻辑修复。

## 功能

- 在 `CreateInfoTransitioningPlayers` 的 Post 中提前调用 `RestoreTransitionedSurvivorBots`。
- 提前创建上一关保存的其余 AI Bot，使进服玩家优先接管带装备的空闲 Bot。
- 给 `RestoreTransitionedSurvivorBots` 的 Pre 返回 `MRES_Supercede`，跳过引擎的第二次恢复，避免旧计数遍历已释放数组。
- Hook `DD::CDirector::IsHumanSpectatorValid` 的 Pre：
  - 读取占位 Bot 的 `m_humanSpectatorUserID`；
  - 使用 `GetClientOfUserId` 判断对应玩家是否仍处于连接状态；
  - 玩家仍然连接时强制返回 `1` 并 `MRES_Supercede`。
- 支持已经连接、但仍在加载、尚未完全进入游戏的过渡玩家。
- 自动在地图开始和回合开始时复位提前恢复状态。
- 提供调试日志开关，可查看占位保护命中的 Bot、userID、客户端连接状态。

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks）
- MetaMod:Source：**1.11+**

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_transition_wrest_fix.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_transition_wrest_fix.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_transition_wrest_fix_enabled` | `1` | 是否启用过渡 Bot 提前恢复与占位保护（0：否 \| 1：是） |
| `l4d2_transition_wrest_fix_debug` | `0` | 调试日志（0：否 \| 1：是） |

## 编译（可选）

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_transition_wrest_fix.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_transition_wrest_fix.smx
```

编译依赖：标准 include（sourcemod / dhooks）。

## 测试要点

- 使用 `All_round_survivor_number_of_players = 1`、`All_round_survivor_target_number_of_players = 1`。
- 让一名新玩家在过渡结束前后快速连接。
- 观察是否还会出现额外的 AI Bot。
- 打开 `l4d2_transition_wrest_fix_debug 1` 后，日志应出现：

```text
[TransitionWrestFix] protect placeholder Bot=... userid=... client=... (connected=1 inGame=0)
```

## 备注

- Windows 下 `CDirector` 地址通过 `CDirectorGlobalLoad` 签名 + 指令内 imm32 读取。
- Windows 签名只匹配 2243 版 `server.dll`；服务器更新后需要重新生成。
