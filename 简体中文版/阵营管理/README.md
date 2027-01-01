# 阵营管理

> [!WARNING]
> 插件会在 `addons/sourcemod/data/All_round_team_restore.txt` 生成持久化文件，用于跨地图记录玩家阵营信息，请务必注意！
>
> 如果你在一台计算机上开了多个服务器，并为了节省空间将部分文件使用硬链接，**千万不要**将持久化文件生成在这些参与硬链接的文件夹中！
>
> 如果你的 `data` 确实需要使用硬链接，可以修改源码 `#define RESTORE_FILE` 后的路径，将持久化文件放入你认为方便的文件夹中。**这个文件夹本身绝对不能参与硬链接！**
>
> **1.0.20 起：** 每次插件装载（`OnPluginStart`，包括服务器启动加载与地图运行中的延迟加载/热重载）都会自动删除已存在的 `All_round_team_restore.txt`，避免上一生命周期遗留记录被当成新一轮老玩家、导致首位连接玩家空等。正常过关/换图不会重新执行 `OnPluginStart`，文件仍由下一张地图的 `OnMapStart` 读取并删除，老玩家恢复不受影响。早期 1.0.1 仅在服务器启动后的首次加载时清理，热重载时不会删除。

> 阵营管理

插件文件：`All_round_team_manager.smx`　源码：`All_round_team_manager.sp`　gamedata：`All_round_team_manager.txt`

当前版本：**1.0.24**

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（全部 Windows 签名基于 2243 `server.dll` 验证唯一匹配）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**

## 依赖插件

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `left4dhooks` | `L4D_*` native 与 `L4D2_OnSavingEntities` 转发 | 必须 |

## 加载顺序

先加载 `left4dhooks`，再加载本插件；不再需要 Block Auto Idle native。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/All_round_team_manager.smx` | `left4dead2/addons/sourcemod/gamedata/All_round_team_manager.txt` |

配置文件默认生成在 `left4dead2/cfg/sourcemod/All_round_team_manager.cfg`（SourceMod 默认路径）；翻译文件位于 `left4dead2/addons/sourcemod/translations/All_round_team_manager.phrases.txt`。

## 主要功能

- 生还者 / 感染者 / 旁观者人数控制与 `All_round_server_max_players` 总人数上限自动修正；
- `sm_away` / `sm_join` / `sm_join2` / `sm_join3` / `sm_timer` 指令与 `jointeam` 拦截；
- Bot 数量动态管理、创建 / 复活 / 踢出 Bot，以及按槽位或平均主武器质量分配装备；
- 老玩家跨地图阵营记录与恢复（SteamID / IP），支持过关与换图两种场景；恢复阶段基于 NavArea 的 `SPAWN_CHECKPOINT` / `SPAWN_PLAYER_START` 属性判定起点安全区，离开时直接传送到已校验的 `PLAYER_START + CHECKPOINT` NavArea，起点无效或生还者已离开时立即解除限制；
- **首次进服旁观视角**：首次被放到旁观者的玩家按开场时序设置一次性 ROAMING 视角——有存活生还者时跟随目标；无存活生还者时清除引擎强制观察状态并传送到生还者出生点（优先通用 `info_survivor_position`，按 `GameMode` 与导航 checkpoint 区域筛选，再回退 `info_player_start`）；普通闲置（2→1）不触发；
- **开局无生还者补 Bot**：首位真人完全连接时/初始旁观视角前，若场上没有生还者，则调用 `SpawnCheck` 补建 Bot；不看 `All_round_automatic_faction`，不做模式检测，首位玩家最终进入旁观者/感染者/生还者均可触发；**绝不在关卡过渡或引擎恢复上一关 Bot 期间调用**，老玩家阶段仍由原有流程补 Bot；每图最多一次，受 `All_round_auto_faction_enable` 总开关约束；
- **过关闲置者自动闲置**：记录为闲置者的老玩家在引擎恢复生还者后，由插件自动执行闲置转换；
- AFK 自动移旁观、AFK 超时踢出（管理员免疫 / 包含管理员可配置）；
- 诊断命令：`sm_collstate`（始终输出）与 `sm_afk_state`（受 `All_round_debug_log` 控制）。

### 老玩家恢复期间的安全区判定与离开拦截（v1.0.19 修复）

**修复的 BUG**

- 现象：`All_round_old_process_calm_time=45` 时，仍有老玩家未连接完成，但生还者已经可以离开安全区；离开后又无法 `go_away_from_keyboard`（`jointeam` / `sm_join*` 等也仍被禁用）。
- 原因 1：旧实现只靠“传送后 0.5 秒内再次触发离开”的**全局频率判断**坏起点。多个生还者/人机先后离开时，正常地图会被误判为“起点无安全区”，于是停止拦截离开；但 `IsOldPhaseRestrictionActive()` 仍为 true，`go_away_from_keyboard`、`jointeam`、sm 指令仍被禁用，直到 `calm_time` 到点或 `check_time` 结束老玩家阶段。
- 原因 2：引擎 `L4D_HasAnySurvivorLeftSafeArea()` 只被用于聊天提示，没有在“生还者真的离开安全区 / 起点无效”时解除老玩家限制；首帧采样也不会处理。
- 原因 3：旧传送调用 `warp_to_start_area`；其底层 `GetPlayerSpawnPosition()` 对模式专属位置/回退路径不校验 `SPAWN_CHECKPOINT`，可能把生还者传到只有 `PLAYER_START` 或非 CHECKPOINT 的 NavArea。传回后引擎仍算作离开安全区，回调再次触发，形成每帧/高频的无意义传送。

**新方法（v1.0.19）**

- 引擎 `SurvivorsInSafeArea` 只看存活生还者的 `LastKnownArea` 是否带 `SPAWN_CHECKPOINT`；`SPAWN_PLAYER_START` 只标识“回合出生点”，单独存在不算安全区。插件直接按同一份 Nav 属性校验起点：
  1. Nav 就绪后一次性扫描全图，优先缓存同时带 `PLAYER_START + CHECKPOINT` 的初始安全区作为传送目标；
  2. 地图没有该组合时，用存活生还者出生时确认过的 `SPAWN_CHECKPOINT` 起点区作为目标；
  3. 地图启动后尚无存活生还者时保持未判定，不按地图启动时间超时；首次出现存活生还者（玩家/Bot）后再等待最多 3 秒完成 Nav 校验。起点无效、缺少 Nav 原生或超时 → 直接判定无法作为安全区拦截，立即解除全部老玩家限制并放行。
- 生还者试图离开安全区时，直接 `TeleportEntity` 到已缓存 NavArea 的中心（Z +18，速度清零），返回 `Plugin_Handled`；不再调用 `warp_to_start_area`，不会传到只有 `PLAYER_START` 的 NavArea。
- Nav 判定尚未完成时只返回 `Plugin_Handled` 等待，不传送到未确定目标；目标确定后下一次回调再传送。
- 判定起点无效，或引擎确认生还者已离开安全区时，立即调用 `LiftOldPhaseRestrictions()`：`calm_time` 不再限制 `go_away_from_keyboard`、`jointeam`、`sm_join*` 等操作；老玩家阶段本身继续等待/恢复，直到全部完成或 `check_time`。
- 旧的“按传送频率判断坏起点”兜底已完整移除：删除 `WARP_RETRIGGER_*`、`g_bWarpedThisPhase`、`g_fLastWarpTime`、各客户端传送时刻/重试数组、`WarpToStartArea()`、`rapidRetrigger` 判定等；只保留“引擎确认已离开 → 解除限制”的安全阀。
- 混合出生点：如果部分出生点不在安全区，引擎仍会为安全区外的生还者触发离开回调，插件将其拉回已校验的 `CHECKPOINT` 起点区；目标不可用时直接解禁。

### 老玩家持久化文件清理（v1.0.20）

- 每次插件装载执行 `OnPluginStart` 时，只要 `addons/sourcemod/data/All_round_team_restore.txt` 存在就删除它，不再区分服务器启动加载与延迟加载/热重载（移除原 `!g_bLateLoad` 限制）；
- 日志：
  - `插件装载（服务器启动加载）：已清除老玩家持久化文件 ...`
  - `插件装载（延迟加载/重载）：已清除老玩家持久化文件 ...`
- 正常过关/换图不会重新执行 `OnPluginStart`，文件仍由下一张地图的 `OnMapStart` → `LoadOldPlayersFromFile()` 读取并删除，老玩家恢复不受影响；
- 目的：解决旧策略只清理首次加载、热重载时保留旧文件，导致上一生命周期记录仍可能被当成本轮老玩家的问题；地图运行中热重载时本来就没有需要跨地图恢复的持久化文件。

> 边界：如果管理员恰好在地图切换瞬间重载/装载插件，合法待恢复文件也会被删除；这是当前“每次 OnPluginStart 清理”的预期取舍。

### 本机服务器 coop 表为空、SteamID 抓取与过关场景（v1.0.21）

- **问题：** `L4D2_OnSavingEntities` 时 `info_changelevel` 有效（引擎明确表示关卡完成），但如果这一刻没抓到真人玩家（本地 listen server 主机瞬时不在游戏内、主机回大厅/重开、或 SteamID 认证尚未稳定），旧逻辑会把 `coop` 为空当作换图，出现“检测到过关… / coop 表为空…按换图场景处理”，并把本图场景降级为换图。
- **场景判定：** `info_changelevel` 有效即保留过关场景标记；`coop` 只决定记录合并来源；`changelevel` 阶段会用 `unify` 兜底抓取玩家并写入，最终仍按过关处理。只有 `info_changelevel` 无效且 `coop` 为空才按换图处理。
- **SteamID 抓取：** `GetClientAuthId(AuthId_Steam2)` 默认严格校验失败后，再用 `validate=false` 尝试，并过滤 `STEAM_ID_PENDING` / `STEAM_ID_LAN` / `BOT`。
- **瞬时状态兜底：** 抓取时只要求客户端仍连接；若 `IsClientInGame` 瞬时为假但已有标识符缓存，则使用缓存继续记录（真正断开的玩家仍由 `OnClientDisconnect` 清除缓存）。
- **诊断日志（`All_round_debug_log 1`）：** 新增 `[Auth]`（原始 auth 与缓存结果）、`[断开]`（缓存标识符/地图切换/过关标记/老玩家阶段）、`[Unify] ... 抓取完成 N 人（连接真人= 游戏内= 缓存回退= 标识符失败= 无标识=）` 及逐客户端跳过原因。
- **本地测试建议：** SourceMod 官方不支持 listen server；主机在章节结束时退出/回大厅时没有玩家可记录，属预期。若 `[Auth]` 显示 `auth=STEAM_ID_LAN` / `STEAM_ID_PENDING`，说明本地服务器没有唯一 SteamID，请改用 IP 匹配（`All_round_old_player_match_mode 2`）或已认证的专用服务器（Linux 专用服务器远端玩家认证稳定，通常不触发该问题）。

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `All_round_cooldown` | `0.2` | 所有命令的共享冷却时间（秒）（至少0.2以防止恶意循环指令） |
| `All_round_Infection_number_of_players` | `0` | 感染者阵营最多能有几名玩家（0：禁用sm_join3） 战役模式须配合control_zombies（或All_round_control_zombies）使用，否则一旦有玩家扮演感染者会导致服务器崩溃！ |
| `All_round_survivor_number_of_players` | `4` | 生还者阵营最多能有几名真人玩家（0：禁止加入）；服务器总槽位中的生还者部分按此值计算 |
| `All_round_survivor_target_number_of_players` | `4` | 配置的生还者总数（真人+Bot）；实际生效值取 `number_of_players` 与该项的较大值，且不改写配置值；决定 `survivor_limit` 与 SpawnCheck |
| `All_round_spectator_number_of_players` | `0` | 旁观者阵营最多能有几名玩家 |
| `All_round_server_max_players` | `0` | 服务器允许的玩家总数上限（0：不限制），超过将自动修正阵营上限；此项限制阵营玩家上限设置，各阵营玩家设置总和超过此值时，会自动修正 |
| `All_round_auto_faction_enable` | `1` | 自动阵营处理总开关（0：进服拦截 / 老玩家处置 / 新玩家分配均不运行，玩家阵营交由游戏本身处理 \| 1：启用）；对抗和药役也适配，可防止连接更快的玩家抢位 |
| `All_round_automatic_faction` | `1` | 新玩家处置模块：为进服玩家分配阵营的策略（0：不分配（进服玩家保持旁观者） \| 1：生还者优先 \| 2：感染者优先 \| 3：平均（人少的一方优先）） |
| `All_round_old_process_check_time` | `120` | 老玩家处置阶段最多持续多少秒（到点后仍未完成处置的老玩家转新玩家流程） |
| `All_round_old_process_calm_time` | `45` | 老玩家处置阶段达到多少秒后，解禁阵营变更、闲置、sm 指令与离开安全区；若生还者已先离开安全区 / 起点不是有效安全区，则立即解禁，不再等待此时间 |
| `All_round_old_player_match_mode` | `1` | 根据什么记录老玩家的阵营（1：Steamid \| 2：IP（适用于盗版服务器） \| 0：关闭） |
| `All_round_give_slot0` | `0` | 主武器给什么：0：不给 \| 131071：所有 \| 7：微冲 \| 1560：霰弹 \| 30720：狙击 \| 31：Tier1 \| 32736：Tier2 \| 98304：M60/榴弹发射器 |
| `All_round_give_slot1` | `0` | 副武器给什么：0：不给 \| 131071：所有（如果选中了近战且该近战在当前地图上未解锁，则会随机给一把） |
| `All_round_give_slot2` | `0` | 投掷物给什么 0：不给 \| 7：所有 |
| `All_round_give_slot3` | `0` | 医疗品给什么 0：不给 \| 15：所有 |
| `All_round_give_slot4` | `0` | 药品给什么 0：不给 \| 3：所有 |
| `All_round_give_type` | `0` | 根据什么来给玩家装备：0：不给 1：每个槽位的设置 \| 2：按其他存活生还者的主武器平均质量（仅主武器；副武器仍走槽位配置） |
| `All_round_give_time` | `1` | 什么时候给玩家装备：0：每次出生时 \| 1：只在本插件创建Bot时 |
| `All_round_director_afk_timeout` | `45` | 本插件判定玩家无操作多少秒后将其移动至旁观者（0：关闭本插件 AFK 移旁观；**不再修改/锁定原版 `director_afk_timeout`**） |
| `All_round_afk_kick` | `2` | 启用普通玩家或管理员挂机超时踢出（总开关，禁用后指令开关也不可用）（0：禁用 \| 1：启用（管理员免疫） \| 2：启用（包括管理员）） |
| `All_round_afk_kick_switch` | `1` | 设置默认开启或关闭自动踢出玩家或管理员? （输入指令!timer 关闭或开启）（0：关闭 \| 1：开启） |
| `All_round_afk_player_kick_time` | `600` | 设置普通玩家挂机超时踢出的时间（秒，不建议低于300秒） |
| `All_round_afk_player_kick_time_admin` | `1800` | 设置管理员挂机超时踢出的时间（秒，不建议低于300秒） |
| `All_round_setleast` | `1` | 是否在删除生还者时尽可能保证角色不重复（0：否 \| 1：是） 需要 l4d2_survivor_identity_manager 和 l4d2_survivor_identity_setleast |
| `All_round_debug_log` | `0` | 是否输出插件调试日志（0：关闭（正常运营） \| 1：开启（排查问题时使用））；启动/错误级提示不受此开关控制 |

> AFK 计时在相机动画期间、以及玩家被特感控制（Hunter / Jockey / Smoker / Charger）期间会暂停。
> 自动移至旁观和挂机踢出两套计时都会暂停，不会把这段时间计入挂机。

## 命令

| 命令 | 权限 | 说明 |
|---|---|---|
| `sm_away` | 所有人 | 切换到旁观者 |
| `sm_join` | 所有人 | 自动分配阵营（生还者优先；生还者 Bot 全灭且感染者有空位时优先感染者） |
| `sm_join2` | 所有人 | 加入生还者 |
| `sm_join3` | 所有人 | 加入感染者 |
> `jointeam 3` 只在游戏原生允许玩家扮演感染者的模式（Versus / Scavenge / Team Versus / Team Scavenge / 相关 mutation）交给插件 `sm_join3` 逻辑；普通战役、真实、生存等模式交给游戏原生处理。`sm_join3` 指令本身仍可在战役模式配合 `control_zombies` 使用。
| `sm_timer` | 所有人 | 管理员开启或关闭普通玩家闲置超时踢出. |
| `sm_afk_state` | 所有人 | 诊断：打印每个玩家的 AFK 计时状态（复活闲置判定用）；受 `All_round_debug_log` 控制，关闭时仅提示请求者 |
| `sm_collstate` | 所有人 | 诊断：打印每个玩家的碰撞状态（幽灵实体排查） |

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_team_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_team_manager.smx
```

编译依赖：SourceMod 自带 include、Left4DHooks 的 `left4dhooks.inc` / `dhooks.inc` 以及包内 `colors.inc`；把 `-i` 指向服务端 `addons/sourcemod/scripting/include`（再叠加本插件 `scripting/include`）即可。

## Windows 测试环境搭建

1. **安装 Windows 服务端**：SteamCMD 下载 L4D2 Dedicated Server（AppID `222860`），`app_update 222860 validate`。
2. **安装 MetaMod:Source**：Windows 版 `mmsource-1.11.x`，解压到 `left4dead2/addons/metamod`，并配置 `left4dead2/addons/metamod.vdf`。
3. **安装 SourceMod**：Windows 版 SourceMod（建议 **1.11 / 1.12**），解压到 `left4dead2/addons/sourcemod`；启动后控制台 `meta list`、`sm version` 确认。
4. **确认 DHooks**：`sm exts list` 中应有 `dhooks`（SM 1.11+ 通常自带；若没有请单独安装 DHooks 扩展）。
5. **放置本插件**：将本插件目录中的 `left4dead2` 合并到服务器根目录（覆盖同名目录）。
6. **放置依赖**：按上文“依赖插件”安装；`sm plugins list` 确认依赖为 `running`。
7. **加载/重载**：控制台 `sm plugins load <插件名>`（或换图），再 `sm plugins list` 检查状态。
8. **看日志**：gamedata 加载失败会 `SetFailState`，错误在 `left4dead2/addons/sourcemod/logs/errors_*.log`。

> **Windows 签名只匹配 2243 版 `server.dll`。**当前 gamedata 已包含并验证全部 23 条 Windows 字节签名（`StopObserverMode`、`UnlockPlayer`、`OnEndChangeLevel`、`JoinNewPlayer` 等）；服务器更新导致签名失效时需要重新生成。

## 测试要点

- 首次旁观视角：有存活生还者时应跟随目标；无存活生还者时应传送到真实生还者出生点（`info_survivor_position`）且不落到 `(-64, 0, 0)`，`move` 不为 `2`；普通闲置（2→1）不应触发首次视角；
- 开局无生还者补 Bot：首图首位玩家旁观或直接进入感染者时，应看到 `[StartupBots]` 与 `[SpawnCheck]` 补出 4 个生还者 Bot；初始视角有 Bot 时应跟随 Bot；过关/老玩家阶段应看到 `[StartupBots] 跳过`，不会提前补 Bot；
- 无 `info_survivor_position` 的地图：应回退 `info_player_start`；两者都没有时保持当前位置 ROAMING；
- 安全区判定与传送（v1.0.19）：正常地图应出现一次 `[SafeArea] Nav 校验：全图 PLAYER_START+CHECKPOINT 初始安全区扫描结果=1` 或 `起点有效（...）`；离开安全区时应只出现 `已传送回 NavArea 起点（PLAYER_START+CHECKPOINT 优先）`，不会反复刷传送日志；
- 坏起点 / 缺 Nav 原生 / 等待超时：不应有 `warp_to_start_area` 传送；应出现 `MarkStartAreaUnsafe` 对应提示并立即解除老玩家限制；
- 换图/出生延迟：地图启动后超过 3 秒仍无存活生还者时，不应出现 `Nav 校验超时：地图启动后未发现存活生还者`；校验应保持等待，待 Bot/玩家在 `SPAWN_CHECKPOINT` 起点区出生后再判定有效；
- `All_round_old_process_calm_time=45` 场景：老玩家尚未完成但生还者已离开安全区或起点无效时，`go_away_from_keyboard`、`jointeam`、`sm_join*` 应立即可用，不再等到 45/120 秒；
- 混合出生点：引擎触发离开回调后，安全区外生还者被传送回已校验的 CHECKPOINT 起点区；目标不可用时直接解禁；
- 过关闲置者：上一关为闲置者（绑定 Bot）的老玩家，下一关引擎恢复生还者后应自动回到闲置者；
- 慢恢复老玩家：过关后延迟恢复/连接的老玩家应持续重试并最终完成，不会一直卡在旁观者；
- 进服自动分配、人数上限、踢 Bot 后角色整理、AFK 计时，以及 `sm_join*` / `sm_away` 行为；
- 开服前放置旧 `All_round_team_restore.txt`，确认服务器启动装载会删除它；地图运行中热重载/延迟加载时也应删除；正常过关/换图不出现“插件装载”清理，仍由下一张地图 `OnMapStart` 读取并删除，老玩家恢复不受影响；
- 本地服务器 / SteamID 测试：开 `All_round_debug_log 1`，确认 `[Auth]` 与 `[Unify]` 抓取汇总；`info_changelevel` 有效而 `coop` 为空时日志应显示“保留过关场景标记，等待 changelevel/unify 兜底”，最终场景仍为过关；若 `连接真人=0` 查看 `[断开]` 是否主机退出/回大厅；若 `auth=STEAM_ID_LAN/PENDING`，改 IP 匹配或专用服务器复测；
- `All_round_debug_log 1` 下检查 `[InitialSpectator]` / `[OldPhase]` / `[ForceGoAway]` 等日志，以及 `sm_afk_state` / `sm_collstate`。

## 备注

- 编译只需要 `left4dhooks`；旧版可选的 `BlockAutoIdle_AllowOnce` native 依赖已移除。

## 翻译

left4dead2/addons/sourcemod/translations/All_round_team_manager.phrases.txt

支持简体中文（chi）、繁体中文（zho）、英文（en）、日文（jp），由 SourceMod 按客户端语言自动选择。

AFK 倒计时和踢出原因也使用此翻译文件；时间单位按客户端语言格式化，例如中文显示 `26 分 20 秒`，英文和日文使用各自格式。

## 开源说明

本插件提供阵营分配、人数上限、AFK 管理和装备分配等功能，并提供一个生还者创建的案例：踢除 Bot 时自动执行 `sm_setleast` 整理角色。

## 版本记录（节选）

- **1.0.24**：修复换图后超过 3 秒仍无存活生还者时误报 `Nav 校验超时：地图启动后未发现存活生还者` 的问题。起点 Nav 校验现在会保持未判定，等首个存活生还者/Bot 出现后才开始最多 3 秒的等待（与 `xiaolinRM_aifortify` 一致），不再因地图加载/出生延迟从地图启动时间起算超时并提前解除老玩家限制。
- **1.0.23**：移除旧版可选的 `BlockAutoIdle_AllowOnce` native 依赖（声明、optional 标记、运行时检查与调用）；插件主动闲置只走直接 `L4D_GoAwayFromKeyboard` 或命令回退路径。若仍运行会拦截直接 GoAway 的旧版 Block-Auto-Idle，请先更新或停用，否则插件主动闲置可能被其拦截。
- **1.0.22**：移除对原版 `director_afk_timeout` 的锁定：不再 FindConVar / Hook / 读写 / 剥离 `FCVAR_NOTIFY` / 强制归零 / 卸载还原；`All_round_director_afk_timeout` 仅控制本插件 `Timer_AfkCheck`；原版是否启用及阈值完全交由服务器/游戏配置，两者同时启用时各自生效；
- **1.0.21**：修复本地服务器 `OnSavingEntities` 时 `coop` 为空把过关场景降级为换图的问题：`info_changelevel` 有效时保留过关标记，`changelevel` 阶段用 `unify` 兜底记录；SteamID 增加 `validate=false` 兜底并过滤 `PENDING/LAN/BOT`；连接中但瞬时不在游戏内时使用缓存标识符；新增 `[Auth]`/`[断开]`/`[Unify]` 抓取诊断日志；
- **1.0.20**：老玩家持久化文件清理改为在每次插件装载（`OnPluginStart`，含延迟加载/热重载）时无条件执行；移除仅 `late=false` 才清理的限制，并同步更新日志与相关注释；正常过关/换图仍由 `OnMapStart` 读取并删除文件；
- **1.0.19**：修复老玩家恢复期间的安全区判定与离开拦截：改用 NavArea 的 `SPAWN_CHECKPOINT` / `PLAYER_START` 校验起点，离开时直接传送到已校验的 `PLAYER_START+CHECKPOINT` NavArea（速度清零），起点无效/已离开时立即解除 `calm_time` 等老玩家限制；完整移除按传送频率判断坏起点的旧兜底与 `warp_to_start_area` 传送；
- **1.0.18**：安全区归属改为只看 `SPAWN_CHECKPOINT`；全图 `PLAYER_START+CHECKPOINT` 一次性扫描 + 有界等待（3 秒），避免长期轮询；
- **1.0.17**：引入 NavArea 属性预校验起点，支持无 `PLAYER_START` 标记但出生在 CHECKPOINT 区的地图；
- **1.0.16**：修复“可离开安全区但无法闲置”：新增 `LiftOldPhaseRestrictions()`，生还者真正离开安全区时立即解除老玩家限制；修复多客户端触发导致的坏起点误判；
- **1.0.15**：新增“开局无生还者补 Bot”：`player_connect_full` 与初始旁观视角前调用 `SpawnCheck`；最高原则为关卡过渡/引擎恢复上一关 Bot 期间绝不调用；不依赖 `All_round_automatic_faction`、不做模式检测；每图仅一次；
- **1.0.14**：修复无生还者兜底出生点选择：优先通用 `info_survivor_position`（`GameMode` + 导航 checkpoint 过滤，不读取 targetname），再回退 `info_player_start`；
- **1.0.13**：日志与注释全面清理；补齐 Windows 字节签名（`StopObserverMode`、`UnlockPlayer`、`OnEndChangeLevel`、`JoinNewPlayer`）；修正过关闲置者自动闲置、待闲置重试定时器、过关未恢复重试等 4 处逻辑缺陷；
- **1.0.12**：修复初始旁观无生还者兜底后实际位置落到 `(-64, 0, 0)`（清除 forced observer 状态并重新进入 ROAMING）；
- **1.0.10**：稳定回退基线；
- **1.0.1**：首次加载自动删除上一服务器生命周期遗留的持久化文件（1.0.20 起扩展为每次插件装载都清理）。
