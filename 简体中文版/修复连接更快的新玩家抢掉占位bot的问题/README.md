# [L4D2] 修复连接更快的新玩家抢掉占位 Bot 的问题

> 本插件修复的是 L4D2 原版过关/换图过渡流程中的 BUG：旧玩家仍在连接或加载时，其过渡占位 Bot 可能被连接更快的新玩家接管；同时上一关其余带装备的生还者 Bot 恢复时机偏晚，进服玩家可能以全新生还者（仅手枪）加入。插件独立运行，不依赖其它插件。

- 插件文件：`l4d2_transition_wrest_fix.smx`
- 源码：`l4d2_transition_wrest_fix.sp`
- gamedata：`l4d2_transition_wrest_fix.txt`

## 问题现象（原版游戏 BUG）

过关/换图时，引擎会执行过渡流程：

1. 为尚未完成连接的旧玩家创建“过渡占位 Bot”，并在其 `m_humanSpectatorUserID` 中记录对应玩家的 UserID。
2. 上一关其余生还者 Bot 要等玩家真正进入服务器后才恢复。

原版逻辑在这个过渡窗口存在两个问题：

- **占位 Bot 被快速连接的新玩家抢走**：旧玩家仍在连接或加载、尚未完全进入游戏时，`CDirector::IsHumanSpectatorValid` 可能把该占位 Bot 判为无效，连接更快的新玩家便会接管本应留给旧玩家的占位 Bot。
- **进服玩家丢失上一关装备**：上一关带装备的生还者 Bot 恢复偏晚，新玩家可能直接以全新生还者（仅手枪）加入，而不是接管上一关保存的 Bot。

这是原版引擎过渡流程自身的问题，本插件独立修复，不依赖其他插件。

## 修复方式

### 1. 提前恢复其余过渡 Bot

Post Hook `DD::CreateInfoTransitioningPlayers`：在占位 Bot 创建完成后，立即调用一次 `RestoreTransitionedSurvivorBots`，把上一关其余生还者 Bot（连同装备）提前恢复出来。后续进服的玩家会优先接管这些 Bot，而不是直接以新角色出生。

### 2. 跳过引擎的第二次恢复

Pre Hook `DD::RestoreTransitionedSurvivorBots`：插件已经提前执行过恢复时返回 `MRES_Supercede`，跳过引擎随后的再次调用。

原因是该函数结束时会把保存的过渡 Bot 数组搬运并清空，但相关保存计数不会同步清零；再次执行时可能使用旧计数访问已经释放的数组，存在野指针/崩溃风险。插件用 `g_bInEarlyRestore` 允许自身提前调用，只拦截引擎的后续调用。

### 3. 保护仍然有效的占位 Bot

Pre Hook `DD::CDirector::IsHumanSpectatorValid`：

- 从参数读取占位 Bot，并读取其 `m_humanSpectatorUserID`；
- 通过 `GetClientOfUserId()` 查找对应玩家；
- 只要该玩家仍处于连接状态（包括正在加载、尚未完成 `IsClientInGame`），就强制将返回值设为 `1` 并 `MRES_Supercede`；
- 这样其他新玩家无法接管该占位 Bot。由于使用 `GetClientOfUserId()` 而不是仅检查 `IsClientInGame()`，正在加载中的旧玩家也会被正确保护。

### 状态复位

- `OnMapStart` 重置提前恢复与“正在提前恢复”状态；
- `round_start` 重置提前恢复状态，保证下一轮过渡可以再次提前恢复。

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_transition_wrest_fix_enabled` | `1` | 是否启用过渡 Bot 提前恢复与占位保护（0：否 \| 1：是） |
| `l4d2_transition_wrest_fix_debug` | `0` | 调试日志（0：否 \| 1：是） |

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks）
- MetaMod:Source：**1.11+**

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_transition_wrest_fix.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_transition_wrest_fix.txt` |

安装后插件自动加载，并在 `left4dead2/cfg/sourcemod/l4d2_transition_wrest_fix.cfg` 生成/读取配置；不需要其他插件或额外配置。

## 编译（可选）

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_transition_wrest_fix.sp -i <SourceMod>/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_transition_wrest_fix.smx
```

编译依赖：SourceMod SDK（`sourcemod`、`sdktools`）和 `dhooks` 扩展的 include。

## 测试要点

- 准备至少两名玩家，在过关/换图时让一名旧玩家连接较慢（处于加载中），同时让另一名新玩家快速连接。
- 观察快速连接的新玩家是否抢走旧玩家的占位 Bot；旧玩家随后进入时是否仍能回到自己的槽位/Bot。
- 观察进服玩家是否接管上一关带装备的生还者 Bot，而不是以仅手枪的全新生还者加入。
- 打开 `l4d2_transition_wrest_fix_debug 1` 后，日志应出现类似内容：

```text
[TransitionWrestFix] protect placeholder Bot=... userid=... client=... (connected=1 inGame=0)
[TransitionWrestFix] 占位 Bot 已创建 → 提前恢复其余过渡 Bot（进服玩家将接管 Bot 而非直接加入）
```

- 可临时设置 `l4d2_transition_wrest_fix_enabled 0` 对比关闭插件前后的过渡行为。

## 备注

- Windows 签名只匹配 2243 版 `server.dll`；服务器更新后需要重新生成或更新 gamedata。
- Linux 使用 `gamedata` 中的符号名定位，不依赖结构体偏移。
- 本插件只处理过渡占位 Bot 与上一关 Bot 的恢复时机，不改变其他游戏逻辑。
