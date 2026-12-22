# 阵营管理

> [!WARNING]
> 插件会在 `addons/sourcemod/data/All_round_team_restore.txt` 生成持久化文件，用于跨地图记录玩家阵营信息，请务必注意！
>
> 如果你在一台计算机上开了多个服务器，并为了节省空间将部分文件使用硬链接，**千万不要**将持久化文件生成在这些参与硬链接的文件夹中！
>
> 如果你的 `data` 确实需要使用硬链接，可以修改源码 `#define RESTORE_FILE` 后的路径，将持久化文件放入你认为方便的文件夹中。**这个文件夹本身绝对不能参与硬链接！**
>
> **1.0.1 起：** 服务器启动后首次加载本插件时，会自动删除上一次服务器生命周期遗留的 `All_round_team_restore.txt`，避免炸服/重启后把旧记录当成新一轮老玩家、导致首位连接玩家空等；正常过关/换图仍会读取并删除该文件以恢复老玩家，不受影响。地图运行中重载插件时不会删除。

> 阵营管理

插件文件：`All_round_team_manager.smx`　源码：`All_round_team_manager.sp`　gamedata：`All_round_team_manager.txt`

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**

## 依赖插件

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `left4dhooks` | `L4D_*` native 与 `L4D2_OnSavingEntities` 转发 | 必须 |
| `All_round_block_auto_idle` | `BlockAutoIdle_AllowOnce` 放行接口；未安装时自动跳过 | 可选 |

## 加载顺序

先加载 `left4dhooks`，再加载本插件；`All_round_block_auto_idle` 可选，未安装不影响本插件加载。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/All_round_team_manager.smx` | `left4dead2/addons/sourcemod/gamedata/All_round_team_manager.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `All_round_cooldown` | `0.2` | 所有命令的共享冷却时间（秒）（至少0.2以防止恶意循环指令） |
| `All_round_Infection_number_of_players` | `0` | 感染者阵营最多能有几名玩家（0：禁用sm_join3） 战役模式须配合control_zombies（或All_round_control_zombies）使用，否则一旦有玩家扮演感染者会导致服务器崩溃！ |
| `All_round_survivor_number_of_players` | `4` | 生还者阵营最多能有几名真人玩家（0：禁止加入）；服务器总槽位中的生还者部分按此值计算 |
| `All_round_survivor_target_number_of_players` | `4` | 配置的生还者总数（真人+Bot）；实际生效值取 `number_of_players` 与该项的较大值，且不改写配置值；决定 `survivor_limit` 与 SpawnCheck |
| `All_round_spectator_number_of_players` | `0` | 旁观者阵营最多能有几名玩家 |
| `All_round_server_max_players` | `0` | 服务器允许的玩家总数上限（0：不限制），超过将自动修正阵营上限 此项限制阵营玩家上限设置，阵营玩家设置超过此值时，会自动修正 |
| `All_round_auto_faction_enable` | `1` | 自动阵营处理总开关（0：整套功能都不运行，完全交由游戏本身处理，非战役类模式必须禁用！ \| 1：启用） |
| `All_round_automatic_faction` | `1` | 新玩家处置模块：为进服玩家分配阵营的策略（0：不分配（进服玩家保持旁观者） \| 1：生还者优先 \| 2：感染者优先 \| 3：平均（人少的一方优先）） |
| `All_round_old_process_check_time` | `30` | 老玩家阵营恢复最多持续多少秒 |
| `All_round_old_player_match_mode` | `1` | 根据什么记录老玩家的阵营（1：Steamid \| 2：IP（适用于盗版服务器） \| 0：关闭） |
| `All_round_give_slot0` | `0` | 主武器给什么 0：不给 \| 31071：所有 7：微冲 1560：霰弹 30720：狙击 31：Tier1, 32736：Tier2, 98304：Tier0 |
| `All_round_give_slot1` | `0` | 副武器给什么 0：不给 \| 131071：所有（如果选中了近战且该近战在当前地图上未解锁,则会随机给一把） |
| `All_round_give_slot2` | `0` | 投掷物给什么 0：不给 \| 7：所有 |
| `All_round_give_slot3` | `0` | 医疗品给什么 0：不给 \| 15：所有 |
| `All_round_give_slot4` | `0` | 药品给什么 0：不给 \| 3：所有 |
| `All_round_give_type` | `0` | 根据什么来给玩家装备 0：不给 1：每个槽位的设置 \| 2：当前存活生还者的平均装备质量（仅主副武器） |
| `All_round_give_time` | `1` | 什么时候给玩家装备 0：每次出生时, 1：只在本插件创建Bot和复活玩家时 |
| `All_round_director_afk_timeout` | `45` | 玩家无操作多少秒将其移动至旁观者（0：关闭功能并解除对director_afk_timeout的锁定） |
| `All_round_afk_kick` | `2` | 启用普通玩家或管理员闲置超时踢出 （总开关，禁用后指令开关也不可用）（0：禁用 \| 1：启用（管理员免疫） \| 2：启用（包括管理员）） |
| `All_round_afk_kick_switch` | `1` | 设置默认开启或关闭自动踢出玩家或管理员? （输入指令!timer 关闭或开启）（0：关闭 \| 1：开启） |
| `All_round_afk_player_kick_time` | `600` | 设置普通玩家闲置超时踢出的时间（秒，不建议低于300秒） |
| `All_round_afk_player_kick_time_admin` | `1800` | 设置管理员闲置超时踢出的时间（秒，不建议低于300秒） |
| `All_round_setleast` | `1` | 是否在删除生还者时尽可能保证角色不重复（0：否 \| 1：是） 需要 l4d2_survivor_identity_manager 和 l4d2_survivor_identity_setleast |
| `All_round_debug_log` | `0` | 是否输出插件调试日志（0：关闭（正常运营） \| 1：开启（排查问题时使用）） |

> AFK 计时在相机动画期间、以及玩家被特感控制（Hunter / Jockey / Smoker / Charger）期间会暂停。
> 自动移至旁观和挂机踢出两套计时都会暂停，不会把这段时间计入挂机。

## 命令

| 命令 | 权限 | 说明 |
|---|---|---|
| `sm_away` | 所有人 | 切换到旁观者 |
| `sm_join` | 所有人 | 自动分配阵营（旁观者优先生还者，其次感染者） |
| `sm_join2` | 所有人 | 加入生还者 |
| `sm_join3` | 所有人 | 加入感染者 |
> `jointeam 3` 只在游戏原生允许玩家扮演感染者的模式（Versus / Scavenge / Team Versus / Team Scavenge / 相关 mutation）交给插件 `sm_join3` 逻辑；普通战役、真实、生存等模式交给游戏原生处理。`sm_join3` 指令本身仍可在战役模式配合 `control_zombies` 使用。
| `sm_timer` | 所有人 | 管理员开启或关闭普通玩家闲置超时踢出. |
| `sm_afk_state` | 所有人 | 诊断：打印每个玩家的 AFK 计时状态（复活闲置判定用） |
| `sm_collstate` | 所有人 | 诊断：打印每个玩家的碰撞状态（幽灵实体排查） |

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_team_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_team_manager.smx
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

- 检查进服自动分配、人数上限、踢 Bot 后角色整理、AFK 计时，以及 `sm_join*` / `sm_away` 行为；另可在开服前放置一个旧 `All_round_team_restore.txt`，确认首次加载会删除它，首位玩家不会等待旧老玩家。

## 备注

- 编译只需要 `left4dhooks`；`BlockAutoIdle_AllowOnce` 是 optional native，运行时不要求 `All_round_block_auto_idle` 存在。

## 翻译

left4dead2/addons/sourcemod/translations/All_round_team_manager.phrases.txt

支持简体中文（chi）、繁体中文（zho）、英文（en）、日文（jp），由 SourceMod 按客户端语言自动选择。

AFK 倒计时和踢出原因也使用此翻译文件；时间单位按客户端语言格式化，例如中文显示 `26 分 20 秒`，英文和日文使用各自格式。

## 开源说明

本插件提供阵营分配、人数上限、AFK 管理和装备分配等功能，并提供一个生还者创建的案例：踢除 Bot 时自动执行 `sm_setleast` 整理角色。
